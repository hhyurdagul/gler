package skald

import "core:math"
import raster "raster"

// Labeled screenshots: every visible button and input gets an outline and a
// tag with its key (`#id` or a path), the selector an agent types to reach it.

@(private)
LABEL_COLOR :: Color{214, 36, 127, 255} // magenta, rare in UIs
@(private)
LABEL_DISABLED :: Color{128, 128, 128, 255}
@(private)
LABEL_FONT_SIZE :: 11
@(private)
LABEL_PAD :: 3

@(private)
paint_labels :: proc(ui: ^UI, out: ^[dynamic]Draw_Cmd) {
	label_node(ui, ui.root, out)
}

@(private)
label_node :: proc(ui: ^UI, i: u32, out: ^[dynamic]Draw_Cmd) {
	if ui.nodes[i].style.display == .None do return
	// Only controls that can be seen and reached: not `visibility: hidden`
	// ones nor those behind an open dialog.
	if is_operable(ui, i) && !hidden(ui, i) && reachable(ui, i) {
		if v := snap(label_rect(ui, i)); v.w > 0 && v.h > 0 do draw_label(ui, i, v, out)
	}
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do label_node(ui, c, out)
}

// Where node `i` shows in the window: its clipped box, through its
// transforms (their bounds), cut by the window.
@(private)
label_rect :: proc(ui: ^UI, i: u32) -> Rect {
	v := clipped_rect(ui, i)
	window := Rect{0, 0, ui.size.x, ui.size.y}
	if full_xf(ui, i, 1) == raster.IDENTITY do return intersect(v, window)
	if v.w <= 0 || v.h <= 0 do return {}
	lo, hi := [2]f32{max(f32), max(f32)}, [2]f32{min(f32), min(f32)}
	for corner in ([4][2]f32{{v.x, v.y}, {v.x + v.w, v.y}, {v.x, v.y + v.h}, {v.x + v.w, v.y + v.h}}) {
		p := to_screen(ui, i, corner)
		lo, hi = {min(lo.x, p.x), min(lo.y, p.y)}, {max(hi.x, p.x), max(hi.y, p.y)}
	}
	return intersect(Rect{lo.x, lo.y, hi.x - lo.x, hi.y - lo.y}, window)
}

@(private)
draw_label :: proc(ui: ^UI, i: u32, v: Rect, out: ^[dynamic]Draw_Cmd) {
	color := LABEL_DISABLED if .Disabled in ui.nodes[i].flags else LABEL_COLOR
	append(out, Draw_Rect{rect = v, border = {1, 1, 1, 1}, border_colors = all_sides(color), opacity = 1})

	key := node_key(ui, i)
	face_index := face_for(ui, ui.nodes[ui.root].style.font, 600)
	face := &ui.fonts.faces[face_index]
	scale := face.em_scale * LABEL_FONT_SIZE
	ascent := math.ceil(face.ascent * scale)
	text_h := ascent - math.floor(face.descent * scale)
	tag := Rect{0, 0, math.ceil(line_width(ui, face, scale, key)) + 2 * LABEL_PAD, text_h + 2}
	// Above the box when there is room, else inside its top edge; kept in the window.
	tag.x = clamp(v.x, 0, max(0, ui.size.x - tag.w))
	tag.y = v.y - tag.h if v.y - tag.h >= 0 else v.y
	append(out, Draw_Rect{rect = tag, radii = {2, 2, 2, 2}, fill = color, opacity = 1})
	paint_line(ui, face_index, LABEL_FONT_SIZE, key, tag.x + LABEL_PAD, tag.y + 1 + ascent, {255, 255, 255, 255}, 1, out)
}

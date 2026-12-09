package skald

import "base:runtime"
import "core:math"
import "core:strings"
import "core:os"
import raster "raster"
import stbtt "vendor:stb/truetype"

Draw_Rect :: struct {
	rect:         Rect,
	radii:        [4]f32,
	border:       [4]f32,
	fill:         Color,
	border_color: Color,
	opacity:      f32,
}

// One glyph's alpha mask placed at integer pixel coordinates.
Draw_Glyph :: struct {
	x, y:    i32,
	w, h:    i32,
	alpha:   []u8, // owned by the glyph cache
	color:   Color,
	opacity: f32,
}

Draw_Cmd :: union {
	Draw_Rect,
	Draw_Glyph,
}

// Rebuilds the draw list from the laid-out tree.
@(private)
paint_tree :: proc(ui: ^UI) {
	clear(&ui.draw)
	paint_node(ui, ui.root, 1)
}

@(private)
paint_node :: proc(ui: ^UI, i: u32, parent_opacity: f32) {
	s := ui.nodes[i].style
	if s.display == .None do return
	opacity := parent_opacity * s.opacity
	r := snap(ui.nodes[i].rect)

	has_border := s.border_width != {} && s.border_color[3] > 0
	if s.background[3] > 0 || has_border {
		append(&ui.draw, Draw_Rect{rect = r, radii = s.radius, border = s.border_width, fill = s.background, border_color = s.border_color, opacity = opacity})
	}

	kind := ui.nodes[i].kind
	if (kind == .Text || kind == .Button) && ui.nodes[i].text != "" {
		paint_text(ui, i, &s, r, opacity)
	}

	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do paint_node(ui, c, opacity)
}

@(private)
paint_text :: proc(ui: ^UI, i: u32, s: ^Style, r: Rect, opacity: f32) {
	if s.color[3] == 0 do return
	face_index := face_for(ui, s.font, s.font_weight)
	face := &ui.fonts.faces[face_index]
	scale := face.em_scale * s.font_size
	lh := line_height_px(face, s)
	ascent := face.ascent * scale
	glyph_h := (face.ascent - face.descent) * scale

	content := Rect {
		r.x + s.border_width[3] + s.padding[3],
		r.y + s.border_width[0] + s.padding[0],
		r.w - s.border_width[1] - s.border_width[3] - s.padding[1] - s.padding[3],
		r.h - s.border_width[0] - s.border_width[2] - s.padding[0] - s.padding[2],
	}
	block := ui.nodes[i].text_size
	top := content.y
	if ui.nodes[i].kind == .Button do top += (content.h - block.y) / 2

	rest := ui.nodes[i].text
	line_top := top
	for {
		nl := strings.index_byte(rest, '\n')
		line := rest if nl < 0 else rest[:nl]
		width := line_width(face, scale, line)
		pen_x := content.x
		switch s.text_align {
		case .Start:
		case .Center: pen_x += (content.w - width) / 2
		case .End:    pen_x += content.w - width
		}
		baseline := math.round(line_top + (lh - glyph_h) / 2 + ascent)

		prev: i32
		for ch in line {
			g := stbtt.FindGlyphIndex(&face.info, ch)
			if prev != 0 do pen_x += f32(stbtt.GetGlyphKernAdvance(&face.info, prev, g)) * scale
			x_floor := math.floor(pen_x)
			sub := u8(math.round((pen_x - x_floor) * 4))
			if sub == 4 {
				x_floor += 1
				sub = 0
			}
			glyph := get_glyph(ui, face_index, g, s.font_size, sub)
			if glyph.w > 0 && glyph.h > 0 {
				append(&ui.draw, Draw_Glyph {
					x = i32(x_floor) + glyph.x0,
					y = i32(baseline) + glyph.y0,
					w = glyph.w,
					h = glyph.h,
					alpha = glyph.alpha,
					color = s.color,
					opacity = opacity,
				})
			}
			adv, lsb: i32
			stbtt.GetGlyphHMetrics(&face.info, g, &adv, &lsb)
			pen_x += f32(adv) * scale
			prev = g
		}

		if nl < 0 do break
		rest = rest[nl + 1:]
		line_top += lh
	}
}

@(private)
get_glyph :: proc(ui: ^UI, face_index: int, g: i32, size: f32, sub: u8) -> Glyph {
	key := Glyph_Key{face = u16(face_index), sub_x = sub, glyph = g, size = u32(size * 64 + 0.5)}
	if cached, ok := ui.fonts.glyphs[key]; ok do return cached

	face := &ui.fonts.faces[face_index]
	scale := face.em_scale * size
	shift := f32(sub) / 4
	x0, y0, x1, y1: i32
	stbtt.GetGlyphBitmapBoxSubpixel(&face.info, g, scale, scale, shift, 0, &x0, &y0, &x1, &y1)
	glyph := Glyph{w = x1 - x0, h = y1 - y0, x0 = x0, y0 = y0}
	if glyph.w > 0 && glyph.h > 0 {
		glyph.alpha = make([]u8, int(glyph.w * glyph.h), ui.allocator)
		stbtt.MakeGlyphBitmapSubpixel(&face.info, raw_data(glyph.alpha), glyph.w, glyph.h, glyph.w, scale, scale, shift, 0, g)
	}
	ui.fonts.glyphs[key] = glyph
	return glyph
}

// Rounds a rect's edges to whole pixels so borders and fills stay crisp.
@(private)
snap :: proc(r: Rect) -> Rect {
	x0, y0 := math.round(r.x), math.round(r.y)
	x1, y1 := math.round(r.x + r.w), math.round(r.y + r.h)
	return Rect{x0, y0, x1 - x0, y1 - y0}
}

// Rasterizes the current frame into a new canvas the size of the window.
render :: proc(ui: ^UI, allocator := context.allocator) -> raster.Canvas {
	update(ui)
	w, h := int(math.ceil(ui.size.x)), int(math.ceil(ui.size.y))
	canvas := raster.make_canvas(w, h, {255, 255, 255, 255}, allocator)
	for cmd in ui.draw {
		switch d in cmd {
		case Draw_Rect:
			raster.fill_box(&canvas, raster.Box {
				rect = raster.Rect{d.rect.x, d.rect.y, d.rect.w, d.rect.h},
				radii = d.radii,
				border = d.border,
				fill = d.fill,
				border_color = d.border_color,
				opacity = d.opacity,
			})
		case Draw_Glyph:
			raster.blend_mask(&canvas, int(d.x), int(d.y), int(d.w), int(d.h), d.alpha, d.color, d.opacity)
		}
	}
	return canvas
}

// PNG of the whole window, or of `node`'s border box when `node` is valid.
screenshot_png :: proc(ui: ^UI, node := Node{}, allocator := context.allocator) -> (data: []byte, ok: bool) {
	canvas := render(ui, context.temp_allocator)
	if valid(ui, node) {
		r := snap(ui.nodes[node.index].rect)
		canvas = raster.crop(&canvas, raster.Rect{r.x, r.y, r.w, r.h}, context.temp_allocator)
	}
	return raster.encode_png(&canvas, allocator)
}

// Writes a PNG of the whole window, or of `node` when valid, to `path`.
screenshot :: proc(ui: ^UI, path: string, node := Node{}) -> bool {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	data, ok := screenshot_png(ui, node, context.temp_allocator)
	return ok && os.write_entire_file(path, data) == nil
}

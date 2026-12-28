package gler

import "core:encoding/endian"
import raster "raster"

// Images on the clipboard (its text: `clipboard`, edit.odin): a screenshot
// to paste, a chart to copy. An app gets them as PNG and gives them by name.

// The image on the clipboard as a PNG file's bytes, whatever program put it
// there: for `add_image`, or to write to a file. `err` says why there are
// none (no image there, or one in a form Gler does not read). Allocated with
// `allocator`. Pasting one raises a Paste_Image event, which is the time to ask; in
// a browser it is the only one.
//
//	case .Paste_Image:
//		png, err := gler.clipboard_image(ui, context.temp_allocator)
//		if err == "" do err = gler.add_image(ui, "pasted", png)
@(require_results)
clipboard_image :: proc(ui: ^UI, allocator := context.allocator) -> (png: []byte, err: string) {
	if is_window_open(ui) do return window_clipboard_image(allocator)
	if ui.main.clip_png == nil do return nil, NO_CLIPBOARD_IMAGE
	return clone_slice(ui.main.clip_png, allocator), ""
}

// Puts the image `image` (a name `add_image`, `add_rgba_image` or `add_canvas`
// got, or a file) on the clipboard instead of what is there. Returns why it
// could not, "" when it is there. A browser allows it only as an answer to the
// user, in a page served over https.
@(require_results)
set_clipboard_image :: proc(ui: ^UI, image: string) -> string {
	p := ui.images[image]
	file: raster.Image
	if p == nil || p.w == 0 {
		// A file: as it is now, and not kept (lookup_image loads one once).
		data, err := sys_read_file(image, context.temp_allocator)
		if err != "" do return "no such image"
		if file, err = raster.decode_image(data, MAX_IMAGE_SIDE, context.temp_allocator); err != "" do return err
		p = &file
	}
	if len(p.pixels) < p.w * p.h do return "a GPU canvas has no pixels to copy"
	c := raster.Canvas{w = p.w, h = p.h, pixels = p.pixels[:p.w * p.h]}
	png, ok := raster.encode_png(&c, ui.main.allocator)
	if !ok do return "the image cannot be written as PNG"
	rich_clip_clear(ui)
	if is_window_open(ui) {
		defer delete(png, ui.main.allocator)
		return window_clipboard_set_image(png, p)
	}
	clipboard_take_png(ui, png)
	return ""
}

@(private)
NO_CLIPBOARD_IMAGE :: "no image on the clipboard"

// Whether the clipboard has an image and no text: what a paste is about then
// (key_down).
@(private)
pastes_image :: proc(ui: ^UI) -> bool {
	if is_window_open(ui) do return window_clipboard_has_image() && clipboard(ui) == ""
	return ui.main.clip_png != nil
}

// The clipboard without a window holds `png` now (owned, main's allocator).
@(private)
clipboard_take_png :: proc(ui: ^UI, png: []byte) {
	m := ui.main
	delete(m.clip_html, m.allocator)
	m.clip_html = ""
	delete(m.clip_png, m.allocator)
	m.clip_png = png
	if png != nil {
		delete(m.clipboard, m.allocator)
		m.clipboard = ""
	}
}

// The size a PNG file's header gives; {0, 0} when it is none.
@(private)
png_size :: proc(png: []byte) -> [2]int {
	if len(png) < 24 || string(png[:8]) != "\x89PNG\r\n\x1a\n" do return {}
	w, _ := endian.get_u32(png[16:], .Big)
	h, _ := endian.get_u32(png[20:], .Big)
	return {int(w), int(h)}
}

// --- BMP: the form images have on Windows' clipboard ---

@(private)
BMP_HEADERS :: 14 + 40 // the file's and the bitmap's

// The pixels of the BMP file `data`, premultiplied, as Windows' clipboard has
// them: 24 or 32 bits each, not compressed. 32 bits whose alpha is all zero
// have none, unless the file says it has some and there is no color either: an
// image with nothing on it.
@(private)
decode_bmp :: proc(data: []byte, allocator := context.allocator) -> (c: raster.Canvas, err: string) {
	NOT_READ :: "an image in a form Gler does not read"
	if len(data) < BMP_HEADERS || data[0] != 'B' || data[1] != 'M' do return {}, NOT_READ
	u32_at :: proc(data: []byte, at: int) -> int {
		v, _ := endian.get_u32(data[at:], .Little)
		return int(v)
	}
	start, header := u32_at(data, 10), u32_at(data, 14)
	w, h := int(i32(u32_at(data, 18))), int(i32(u32_at(data, 22)))
	bits, form := u32_at(data, 28) & 0xffff, u32_at(data, 30)
	down := h < 0 // its first row is the top one
	h = abs(h)
	if header < 40 || w <= 0 || h <= 0 || w > 1 << 15 || h > 1 << 15 || (bits != 24 && bits != 32) || (form != 0 && form != 3) do return {}, NOT_READ
	if form == 3 {
		// Which bits are which color: blue, green, red from the low end, as
		// every program writes them. (The masks follow a 40-byte header.)
		if bits != 32 || len(data) < BMP_HEADERS + 12 || u32_at(data, 54) != 0xff0000 || u32_at(data, 58) != 0xff00 || u32_at(data, 62) != 0xff do return {}, NOT_READ
		if header == 40 do start = max(start, BMP_HEADERS + 12)
	}
	alpha := form == 3 && header >= 56 && len(data) >= 70 && data[66] | data[67] | data[68] == 0 && data[69] == 255 // (its mask)
	n := bits / 8
	stride := (w * n + 3) &~ 3
	if start < BMP_HEADERS || start > len(data) || (len(data) - start) / stride < h do return {}, NOT_READ
	c = {w = w, h = h, pixels = make([][4]u8, w * h, allocator)}
	seen, colored := false, false // some alpha, some color
	for y in 0 ..< h {
		row := data[start + (y if down else h - 1 - y) * stride:][:w * n]
		for &p, x in c.pixels[y * w:][:w] {
			s := row[x * n:][:n]
			p = {s[2], s[1], s[0], s[3] if n == 4 else 255}
			seen ||= p[3] != 0
			colored ||= p[0] | p[1] | p[2] != 0
		}
	}
	opaque := !seen && (colored || !alpha)
	for &p in c.pixels {
		if opaque do p[3] = 255
		a := u32(p[3])
		if a != 255 do p = {u8((u32(p[0]) * a + 127) / 255), u8((u32(p[1]) * a + 127) / 255), u8((u32(p[2]) * a + 127) / 255), p[3]}
	}
	return c, ""
}

// `c` as a BMP file, 32 bits a pixel, straight alpha.
@(private)
encode_bmp :: proc(c: ^raster.Canvas, allocator := context.allocator) -> []byte {
	out := make([]byte, BMP_HEADERS + c.w * c.h * 4, allocator)
	out[0], out[1] = 'B', 'M'
	for v in ([][2]int{{2, len(out)}, {10, BMP_HEADERS}, {14, 40}, {18, c.w}, {22, c.h}, {26, 1 | 32 << 16}, {34, c.w * c.h * 4}}) do endian.put_u32(out[v[0]:], .Little, u32(v[1]))
	for y in 0 ..< c.h do for p, x in c.pixels[(c.h - 1 - y) * c.w:][:c.w] {
		s := raster.unpremultiply(p)
		at := BMP_HEADERS + (y * c.w + x) * 4
		out[at], out[at + 1], out[at + 2], out[at + 3] = s[2], s[1], s[0], s[3]
	}
	return out
}

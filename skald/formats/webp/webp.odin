// WebP images, opted into: importing this package registers the format, so
// `image(src)` and `add_image` read WebP files too. Lossless (VP8L) and
// lossy (VP8) images decode as libwebp decodes them (the pixels dwebp and
// browsers give), with their alpha (an ALPH chunk, raw or lossless, and its
// filters); of an animated WebP the first frame shows, on a transparent
// canvas of the animation's size. An app that does not import it carries
// no WebP decoder, and its WebP files are not loaded ("format not enabled:
// import skald/formats/webp").
//
//	import _ "skald/formats/webp"
package skald_webp

import "base:runtime"
import prefix "../prefix"
import raster "../../raster"

@(init, private)
register :: proc "contextless" () {
	raster.register_image_format({"webp", raster.webp_sniff, decode, nil})
}

// The most pixels an image (or an animation's canvas) may have, what PNG and
// JPEG images may (core:image's MAX_DIMENSIONS): the format's own limit is
// 16384 × 16384, which a file of 34 bytes can ask for, and decoding it
// took over 2 GB.
MAX_PIXELS :: 1 << 26

// WebP bytes to their RGBA samples (8 bits, straight alpha), made with
// `allocator`. Returns an error message (temp-allocated or static), ""
// when decoded.
decode :: proc(data: []byte, allocator: runtime.Allocator) -> (raster.Image_Samples, string) {
	if !raster.webp_sniff(data) do return {}, "not a WebP image"
	riff_size := u64(le32(data[4:]))
	if riff_size < 12 do return {}, "damaged WebP image (RIFF size)"
	if riff_size + 8 > u64(len(data)) do return {}, "damaged WebP image (truncated)"
	chunks := data[12:int(riff_size) + 8]
	first, ok := next_chunk(&chunks)
	if !ok do return {}, "damaged WebP image (truncated)"
	switch first.tag {
	case "VP8 ", "VP8L":
		return decode_frame(first, {}, allocator)
	case "VP8X":
		if len(first.data) < 10 do return {}, "damaged WebP image (VP8X)"
		flags := first.data[0]
		cw := int(le24(first.data[4:])) + 1
		ch := int(le24(first.data[7:])) + 1
		if i64(cw) * i64(ch) > MAX_PIXELS do return {}, "WebP image too large"
		if flags & 0x02 != 0 { // animated: the first frame
			for {
				c := next_chunk(&chunks) or_break
				if c.tag != "ANMF" do continue
				if len(c.data) < 16 do return {}, "damaged WebP image (ANMF)"
				fx, fy := 2 * int(le24(c.data[0:])), 2 * int(le24(c.data[3:]))
				fw, fh := int(le24(c.data[6:])) + 1, int(le24(c.data[9:])) + 1
				if fx + fw > cw || fy + fh > ch do return {}, "damaged WebP image (a frame out of the canvas)"
				sub := c.data[16:]
				alpha, bitstream, err := frame_chunks(&sub)
				if err != "" do return {}, err
				frame, ferr := decode_frame(bitstream, alpha, context.temp_allocator)
				if ferr != "" do return {}, ferr
				if frame.w != fw || frame.h != fh do return {}, "damaged WebP image (a frame's size)"
				canvas, merr := make([]u8, cw * ch * 4, allocator)
				if merr != nil do return {}, "WebP image too large"
				for y in 0 ..< fh do copy(canvas[((fy + y) * cw + fx) * 4:][:fw * 4], frame.pixels[y * fw * 4:][:fw * 4])
				return {cw, ch, 4, 8, canvas}, ""
			}
			return {}, "damaged WebP image (no frame)"
		}
		alpha, bitstream, err := frame_chunks(&chunks)
		if err != "" do return {}, err
		s, ferr := decode_frame(bitstream, alpha, allocator)
		if ferr == "" && (s.w != cw || s.h != ch) do return {}, "damaged WebP image (its size differs from the canvas's)"
		return s, ferr
	}
	return {}, "damaged WebP image (no bitstream)"
}

@(private)
Chunk :: struct {
	tag:  string,
	data: []u8,
}

@(private)
le24 :: proc(b: []u8) -> u32 {return u32(b[0]) | u32(b[1]) << 8 | u32(b[2]) << 16}
@(private)
le32 :: proc(b: []u8) -> u32 {return le24(b) | u32(b[3]) << 24}

// The next RIFF chunk of `rest`, taken off it (padded to an even size).
@(private)
next_chunk :: proc(rest: ^[]u8) -> (c: Chunk, ok: bool) {
	if len(rest) < 8 do return
	size32 := le32(rest[4:])
	if u64(size32) > u64(len(rest) - 8) do return
	size := int(size32)
	c = {string(rest[:4]), rest[8:][:size]}
	rest^ = rest[min(8 + size + size & 1, len(rest)):]
	return c, true
}

// A still frame's chunks: an optional ALPH, then VP8 or VP8L (others,
// like ICCP, passed over).
@(private)
frame_chunks :: proc(rest: ^[]u8) -> (alpha, bitstream: Chunk, err: string) {
	for {
		c := next_chunk(rest) or_break
		switch c.tag {
		case "ALPH": if alpha.tag == "" do alpha = c
		case "VP8 ", "VP8L": return alpha, c, ""
		}
	}
	return {}, {}, "damaged WebP image (no bitstream)"
}

// A frame's RGBA from its bitstream chunk and, for VP8, its ALPH chunk.
@(private)
decode_frame :: proc(bitstream, alpha: Chunk, allocator: runtime.Allocator) -> (raster.Image_Samples, string) {
	if bitstream.tag == "VP8L" {
		argb, w, h, err := decode_vp8l(bitstream.data, context.temp_allocator)
		if err != "" do return {}, err
		out, merr := make([]u8, w * h * 4, allocator)
		if merr != nil do return {}, "WebP image too large"
		for p, k in argb do out[4 * k], out[4 * k + 1], out[4 * k + 2], out[4 * k + 3] = u8(p >> 16), u8(p >> 8), u8(p), u8(p >> 24)
		return {w, h, 4, 8, out}, ""
	}
	dec, err := decode_vp8(bitstream.data, context.temp_allocator)
	if err != "" do return {}, err
	out, merr := make([]u8, dec.w * dec.h * 4, allocator)
	if merr != nil do return {}, "WebP image too large"
	vp8_to_rgba(&dec, out)
	if alpha.tag != "" {
		if aerr := decode_alpha(alpha.data, dec.w, dec.h, out); aerr != "" {
			delete(out, allocator)
			return {}, aerr
		}
	}
	return {dec.w, dec.h, 4, 8, out}, ""
}

// An ALPH chunk's alpha plane into the A of each RGBA pixel of `out`.
@(private)
decode_alpha :: proc(data: []u8, w, h: int, out: []u8) -> string {
	DAMAGED :: "damaged WebP image (alpha)"
	if len(data) < 1 do return DAMAGED
	method, filter, pre, reserved := data[0] & 3, data[0] >> 2 & 3, data[0] >> 4 & 3, data[0] >> 6
	if method > 1 || pre > 1 || reserved != 0 do return DAMAGED
	plane := make([]u8, w * h, context.temp_allocator)
	if method == 0 {
		if len(data) - 1 < w * h do return DAMAGED
		copy(plane, data[1:][:w * h])
	} else {
		d := Lossless{r = prefix.reader(data[1:]), allocator = context.temp_allocator}
		argb, err := decode_lossless_stream(&d, w, h)
		if err != "" do return err
		for p, k in argb do plane[k] = u8(p >> 8) // the green channel
	}
	// Unfiltering: each value plus its prediction from the left (row 0,
	// and filter 1), above (column 0, and filter 2) or the gradient.
	for y in 0 ..< h {
		row := plane[y * w:][:w]
		if filter == 0 do break
		if y == 0 {
			for x in 1 ..< w do row[x] += row[x - 1]
			continue
		}
		up := plane[(y - 1) * w:][:w]
		row[0] += up[0]
		for x in 1 ..< w {
			switch filter {
			case 1: row[x] += row[x - 1]
			case 2: row[x] += up[x]
			case:   row[x] += u8(clamp(int(row[x - 1]) + int(up[x]) - int(up[x - 1]), 0, 255))
			}
		}
	}
	for a, k in plane do out[4 * k + 3] = a
	return ""
}

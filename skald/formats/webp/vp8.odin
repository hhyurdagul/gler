package skald_webp

import "base:runtime"

// WebP lossy: a VP8 key frame (RFC 6386), decoded as libwebp decodes it
// (its arithmetic to the bit: what dwebp and browsers show), then turned
// to RGB with libwebp's "fancy" upsampling of the chroma.

// The boolean decoder, libwebp's (VP8GetBit): `range` is the range less
// one, `bits` how many bits of `value` lie below the current 8.
@(private)
Bool_Reader :: struct {
	data:  []u8,
	pos:   int,
	value: u64,
	range: u32,
	bits:  int,
	eof:   bool, // read past the end
}

@(private)
bool_reader :: proc(data: []u8) -> Bool_Reader {
	br := Bool_Reader{data = data, range = 255 - 1, bits = -8}
	load_byte(&br)
	return br
}

@(private)
load_byte :: #force_inline proc(br: ^Bool_Reader) {
	if br.pos < len(br.data) {
		br.bits += 8
		br.value = u64(br.data[br.pos]) | br.value << 8
		br.pos += 1
	} else if !br.eof {
		br.value <<= 8
		br.bits += 8
		br.eof = true
	} else {
		br.bits = 0
	}
}

@(private)
get_bit :: #force_inline proc(br: ^Bool_Reader, prob: u8) -> int {
	range := br.range
	if br.bits < 0 do load_byte(br)
	pos := uint(br.bits)
	split := (range * u32(prob)) >> 8
	value := u32(br.value >> pos)
	bit := value > split
	if bit {
		range -= split
		br.value -= u64(split + 1) << pos
	} else {
		range = split + 1
	}
	shift := 7 ~ log2_floor(range)
	range <<= shift
	br.bits -= int(shift)
	br.range = range - 1
	return int(bit)
}

@(private)
log2_floor :: #force_inline proc(v: u32) -> u32 {
	n: u32
	for v >> (n + 1) != 0 do n += 1
	return n
}

// ±v by a bit of probability 1/2, as libwebp's VP8GetSigned reads it.
@(private)
get_signed :: #force_inline proc(br: ^Bool_Reader, v: int) -> int {
	if br.bits < 0 do load_byte(br)
	pos := uint(br.bits)
	split := br.range >> 1
	value := u32(br.value >> pos)
	mask := u32(i32(split - value) >> 31) // all ones when the bit is 1
	br.bits -= 1
	br.range += mask
	br.range |= 1
	br.value -= u64((split + 1) & mask) << pos
	m := int(i32(mask))
	return (v ~ m) - m
}

@(private)
get_value :: proc(br: ^Bool_Reader, n: int) -> int {
	v := 0
	for k := n - 1; k >= 0; k -= 1 do v |= get_bit(br, 0x80) << uint(k)
	return v
}

@(private)
get_signed_value :: proc(br: ^Bool_Reader, n: int) -> int {
	v := get_value(br, n)
	return -v if get_bit(br, 0x80) == 1 else v
}

// Prediction modes: 4×4 ones, and 16×16 and chroma ones by the same numbers.
@(private)
B_DC_PRED, B_TM_PRED, B_VE_PRED, B_HE_PRED, B_RD_PRED, B_VR_PRED, B_LD_PRED, B_VL_PRED, B_HD_PRED, B_HU_PRED :: 0, 1, 2, 3, 4, 5, 6, 7, 8, 9
@(private)
DC_PRED, TM_PRED, V_PRED, H_PRED :: 0, 1, 2, 3
// DC without the samples above, left or either.
@(private)
DC_NOTOP, DC_NOLEFT, DC_NOTOPLEFT :: 4, 5, 6

@(private)
BANDS := [17]u8{0, 1, 2, 3, 6, 4, 5, 6, 6, 6, 6, 6, 6, 6, 6, 7, 0}
@(private)
ZIGZAG := [16]u8{0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15}
@(private)
CAT3456 := [4][]u8{{173, 148, 140}, {176, 155, 140, 135}, {180, 157, 141, 134, 130}, {254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129}}

@(private)
DC_TABLE := [128]u8 {
	4, 5, 6, 7, 8, 9, 10, 10, 11, 12, 13, 14, 15, 16, 17, 17,
	18, 19, 20, 20, 21, 21, 22, 22, 23, 23, 24, 25, 25, 26, 27, 28,
	29, 30, 31, 32, 33, 34, 35, 36, 37, 37, 38, 39, 40, 41, 42, 43,
	44, 45, 46, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58,
	59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74,
	75, 76, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 88, 89,
	91, 93, 95, 96, 98, 100, 101, 102, 104, 106, 108, 110, 112, 114, 116, 118,
	122, 124, 126, 128, 130, 132, 134, 136, 138, 140, 143, 145, 148, 151, 154, 157,
}

@(private)
AC_TABLE := [128]u16 {
	4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19,
	20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35,
	36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51,
	52, 53, 54, 55, 56, 57, 58, 60, 62, 64, 66, 68, 70, 72, 74, 76,
	78, 80, 82, 84, 86, 88, 90, 92, 94, 96, 98, 100, 102, 104, 106, 108,
	110, 112, 114, 116, 119, 122, 125, 128, 131, 134, 137, 140, 143, 146, 149, 152,
	155, 158, 161, 164, 167, 170, 173, 177, 181, 185, 189, 193, 197, 201, 205, 209,
	213, 217, 221, 225, 229, 234, 239, 245, 249, 254, 259, 264, 269, 274, 279, 284,
}

// A segment's dequantization factors (DC, AC) of each kind of block.
@(private)
Quant :: struct {
	y1, y2, uv: [2]int,
}

// A macroblock's loop filtering.
@(private)
Filter_Info :: struct {
	limit, ilevel, hev: u8,
	inner:              bool,
}

@(private)
Lossy :: struct {
	br:                                        Bool_Reader,
	parts:                                     [8]Bool_Reader,
	nparts:                                    int,
	w, h, mb_w, mb_h:                          int,
	use_segment, update_map, absolute_delta:   bool,
	quantizer, filter_strength:                [4]int,
	segment_probs:                             [3]u8,
	simple:                                    bool,
	level, sharpness:                          int,
	use_lf_delta:                              bool,
	ref_lf_delta, mode_lf_delta:               [4]int,
	filter_type:                               int, // 0 none, 1 simple, 2 complex
	dqm:                                       [4]Quant,
	fstrengths:                                [4][2]Filter_Info,
	probs:                                     [4][8][3][11]u8,
	use_skip:                                  bool,
	skip_p:                                    u8,
	// Each macroblock's state while its row is parsed.
	intra_t:                                   []u8, // the 4×4 modes along the bottom of the row above
	intra_l:                                   [4]u8,
	nz_t, nz_dc_t:                             []u8, // the non-zero flags of the blocks above
	nz_l, nz_dc_l:                             u8,
	// The planes (unfiltered while macroblocks are reconstructed).
	y, u, v:                                   []u8,
	y_stride, uv_stride:                       int,
	finfo:                                     []Filter_Info,
}

// One macroblock as parsed.
@(private)
Macroblock :: struct {
	segment:                 int,
	skip, is_i4x4:           bool,
	imodes:                  [16]u8, // its 16 4×4 modes, or the 16×16 mode first
	uvmode:                  u8,
	coeffs:                  [384]i16,
	non_zero_y, non_zero_uv: u32,
}

// The YUV planes of the VP8 frame `data` (a 'VP8 ' chunk's payload).
@(private)
decode_vp8 :: proc(data: []u8, allocator: runtime.Allocator) -> (dec: Lossy, err: string) {
	DAMAGED :: "damaged WebP image (lossy bitstream)"
	if len(data) < 10 do return {}, DAMAGED
	bits := u32(data[0]) | u32(data[1]) << 8 | u32(data[2]) << 16
	if bits & 1 != 0 do return {}, "damaged WebP image (not a key frame)"
	if (bits >> 1) & 7 > 3 || (bits >> 4) & 1 == 0 do return {}, DAMAGED
	part_len := int(bits >> 5)
	if data[3] != 0x9d || data[4] != 0x01 || data[5] != 0x2a do return {}, DAMAGED
	dec.w = int(u32(data[7]) << 8 | u32(data[6])) & 0x3fff
	dec.h = int(u32(data[9]) << 8 | u32(data[8])) & 0x3fff
	if dec.w == 0 || dec.h == 0 do return {}, DAMAGED
	dec.mb_w, dec.mb_h = (dec.w + 15) >> 4, (dec.h + 15) >> 4
	buf := data[10:]
	if part_len > len(buf) do return {}, "damaged WebP image (truncated)"
	dec.br = bool_reader(buf[:part_len])
	buf = buf[part_len:]
	br := &dec.br
	dec.segment_probs = {255, 255, 255}
	dec.absolute_delta = true
	_ = get_value(br, 2) // color space and clamping type
	// Segments.
	dec.use_segment = get_bit(br, 0x80) == 1
	if dec.use_segment {
		dec.update_map = get_bit(br, 0x80) == 1
		if get_bit(br, 0x80) == 1 {
			dec.absolute_delta = get_bit(br, 0x80) == 1
			for &q in dec.quantizer do q = get_signed_value(br, 7) if get_bit(br, 0x80) == 1 else 0
			for &f in dec.filter_strength do f = get_signed_value(br, 6) if get_bit(br, 0x80) == 1 else 0
		}
		if dec.update_map do for &p in dec.segment_probs do p = u8(get_value(br, 8)) if get_bit(br, 0x80) == 1 else 255
	}
	// The loop filter.
	dec.simple = get_bit(br, 0x80) == 1
	dec.level = get_value(br, 6)
	dec.sharpness = get_value(br, 3)
	dec.use_lf_delta = get_bit(br, 0x80) == 1
	if dec.use_lf_delta && get_bit(br, 0x80) == 1 {
		for &d in dec.ref_lf_delta do if get_bit(br, 0x80) == 1 do d = get_signed_value(br, 6)
		for &d in dec.mode_lf_delta do if get_bit(br, 0x80) == 1 do d = get_signed_value(br, 6)
	}
	dec.filter_type = 0 if dec.level == 0 else 1 if dec.simple else 2
	if br.eof do return {}, DAMAGED
	// The token partitions: their sizes (3 bytes each, the last's implied).
	dec.nparts = 1 << uint(get_value(br, 2))
	last := dec.nparts - 1
	if len(buf) < 3 * last do return {}, "damaged WebP image (truncated)"
	start := 3 * last
	for p in 0 ..< last {
		size := int(buf[3 * p]) | int(buf[3 * p + 1]) << 8 | int(buf[3 * p + 2]) << 16
		size = min(size, len(buf) - start)
		dec.parts[p] = bool_reader(buf[start:][:size])
		start += size
	}
	if start >= len(buf) do return {}, "damaged WebP image (truncated)"
	dec.parts[last] = bool_reader(buf[start:])
	parse_quant(&dec)
	_ = get_bit(br, 0x80) // update the probabilities: a key frame's are its own
	for t in 0 ..< 4 do for b in 0 ..< 8 do for c in 0 ..< 3 do for p in 0 ..< 11 {
		dec.probs[t][b][c][p] = u8(get_value(br, 8)) if get_bit(br, COEFF_UPDATE_PROBS[t][b][c][p]) == 1 else COEFF_PROBS[t][b][c][p]
	}
	dec.use_skip = get_bit(br, 0x80) == 1
	if dec.use_skip do dec.skip_p = u8(get_value(br, 8))
	if br.eof do return {}, DAMAGED
	precompute_filter_strengths(&dec)

	if dec.w * dec.h > MAX_PIXELS do return {}, "WebP image too large"
	dec.y_stride, dec.uv_stride = dec.mb_w * 16, dec.mb_w * 8
	merr: runtime.Allocator_Error
	planes: []u8
	planes, merr = make([]u8, dec.y_stride * dec.mb_h * 16 + 2 * dec.uv_stride * dec.mb_h * 8, allocator)
	if merr != nil do return {}, "WebP image too large"
	dec.y = planes[:dec.y_stride * dec.mb_h * 16]
	dec.u = planes[len(dec.y):][:dec.uv_stride * dec.mb_h * 8]
	dec.v = planes[len(dec.y) + len(dec.u):]
	dec.finfo = make([]Filter_Info, dec.mb_w * dec.mb_h, allocator)
	dec.intra_t = make([]u8, 4 * dec.mb_w, allocator)
	dec.nz_t = make([]u8, dec.mb_w, allocator)
	dec.nz_dc_t = make([]u8, dec.mb_w, allocator)
	mbs := make([]Macroblock, dec.mb_w, allocator)
	for mb_y in 0 ..< dec.mb_h {
		// The row's modes (first partition), then each macroblock's
		// coefficients (its token partition) and pixels.
		dec.intra_l = {}
		for &mb, mb_x in mbs do parse_intra_mode(&dec, &mb, mb_x)
		if br.eof do return {}, "damaged WebP image (truncated)"
		dec.nz_l, dec.nz_dc_l = 0, 0
		tokens := &dec.parts[mb_y & last]
		for &mb, mb_x in mbs {
			skip := dec.use_skip && mb.skip
			if !skip {
				skip = parse_residuals(&dec, &mb, mb_x, tokens)
			} else {
				dec.nz_l, dec.nz_t[mb_x] = 0, 0
				if !mb.is_i4x4 do dec.nz_dc_l, dec.nz_dc_t[mb_x] = 0, 0
				mb.non_zero_y, mb.non_zero_uv = 0, 0
			}
			if dec.filter_type > 0 {
				f := dec.fstrengths[mb.segment][int(mb.is_i4x4)]
				f.inner = f.inner || !skip
				dec.finfo[mb_y * dec.mb_w + mb_x] = f
			}
			if tokens.eof do return {}, "damaged WebP image (truncated)"
			reconstruct(&dec, &mb, mb_x, mb_y)
		}
	}
	if dec.filter_type > 0 do for mb_y in 0 ..< dec.mb_h do for mb_x in 0 ..< dec.mb_w do filter_mb(&dec, mb_x, mb_y)
	return dec, ""
}

@(private)
parse_quant :: proc(dec: ^Lossy) {
	br := &dec.br
	base := get_value(br, 7)
	delta :: proc(br: ^Bool_Reader) -> int {return get_signed_value(br, 4) if get_bit(br, 0x80) == 1 else 0}
	dy1_dc := delta(br)
	dy2_dc := delta(br)
	dy2_ac := delta(br)
	duv_dc := delta(br)
	duv_ac := delta(br)
	for &m, s in dec.dqm {
		q := base
		if dec.use_segment {
			q = dec.quantizer[s]
			if !dec.absolute_delta do q += base
		}
		m.y1 = {int(DC_TABLE[clamp(q + dy1_dc, 0, 127)]), int(AC_TABLE[clamp(q, 0, 127)])}
		m.y2 = {int(DC_TABLE[clamp(q + dy2_dc, 0, 127)]) * 2, max(int(AC_TABLE[clamp(q + dy2_ac, 0, 127)]) * 101581 >> 16, 8)}
		m.uv = {int(DC_TABLE[clamp(q + duv_dc, 0, 117)]), int(AC_TABLE[clamp(q + duv_ac, 0, 127)])}
	}
}

@(private)
precompute_filter_strengths :: proc(dec: ^Lossy) {
	if dec.filter_type == 0 do return
	for s in 0 ..< 4 {
		base := dec.level
		if dec.use_segment {
			base = dec.filter_strength[s]
			if !dec.absolute_delta do base += dec.level
		}
		for i4x4 in 0 ..= 1 {
			info := &dec.fstrengths[s][i4x4]
			level := base
			if dec.use_lf_delta {
				level += dec.ref_lf_delta[0]
				if i4x4 == 1 do level += dec.mode_lf_delta[0]
			}
			level = clamp(level, 0, 63)
			if level > 0 {
				ilevel := level
				if dec.sharpness > 0 {
					ilevel >>= uint(2 if dec.sharpness > 4 else 1)
					ilevel = min(ilevel, 9 - dec.sharpness)
				}
				ilevel = max(ilevel, 1)
				info.ilevel = u8(ilevel)
				info.limit = u8(2 * level + ilevel)
				info.hev = 2 if level >= 40 else 1 if level >= 15 else 0
			} else {
				info.limit = 0
			}
			info.inner = i4x4 == 1
		}
	}
}

@(private)
parse_intra_mode :: proc(dec: ^Lossy, mb: ^Macroblock, mb_x: int) {
	br := &dec.br
	top := dec.intra_t[4 * mb_x:][:4]
	mb.segment = 0
	if dec.update_map {
		p := &dec.segment_probs
		mb.segment = get_bit(br, p[1]) if get_bit(br, p[0]) == 0 else get_bit(br, p[2]) + 2
	}
	if dec.use_skip do mb.skip = get_bit(br, dec.skip_p) == 1
	mb.is_i4x4 = get_bit(br, 145) == 0
	if !mb.is_i4x4 {
		ymode: u8
		if get_bit(br, 156) == 1 {
			ymode = TM_PRED if get_bit(br, 128) == 1 else H_PRED
		} else {
			ymode = V_PRED if get_bit(br, 163) == 1 else DC_PRED
		}
		mb.imodes[0] = ymode
		for &t in top do t = ymode
		for &l in dec.intra_l do l = ymode
	} else {
		for y in 0 ..< 4 {
			ymode := dec.intra_l[y]
			for x in 0 ..< 4 {
				prob := &BMODE_PROBS[top[x]][ymode]
				switch {
				case get_bit(br, prob[0]) == 0: ymode = B_DC_PRED
				case get_bit(br, prob[1]) == 0: ymode = B_TM_PRED
				case get_bit(br, prob[2]) == 0: ymode = B_VE_PRED
				case get_bit(br, prob[3]) == 0:
					if get_bit(br, prob[4]) == 0 do ymode = B_HE_PRED
					else do ymode = B_RD_PRED if get_bit(br, prob[5]) == 0 else B_VR_PRED
				case get_bit(br, prob[6]) == 0: ymode = B_LD_PRED
				case get_bit(br, prob[7]) == 0: ymode = B_VL_PRED
				case:                           ymode = B_HD_PRED if get_bit(br, prob[8]) == 0 else B_HU_PRED
				}
				top[x] = ymode
			}
			copy(mb.imodes[4 * y:][:4], top)
			dec.intra_l[y] = ymode
		}
	}
	switch {
	case get_bit(br, 142) == 0: mb.uvmode = DC_PRED
	case get_bit(br, 114) == 0: mb.uvmode = V_PRED
	case:                       mb.uvmode = TM_PRED if get_bit(br, 183) == 1 else H_PRED
	}
}

@(private)
get_large_value :: proc(br: ^Bool_Reader, p: ^[11]u8) -> int {
	if get_bit(br, p[3]) == 0 {
		if get_bit(br, p[4]) == 0 do return 2
		return 3 + get_bit(br, p[5])
	}
	if get_bit(br, p[6]) == 0 {
		if get_bit(br, p[7]) == 0 do return 5 + get_bit(br, 159)
		v := 7 + 2 * get_bit(br, 165)
		return v + get_bit(br, 145)
	}
	bit1 := get_bit(br, p[8])
	bit0 := get_bit(br, p[9 + bit1])
	cat := 2 * bit1 + bit0
	v := 0
	for prob in CAT3456[cat] do v += v + get_bit(br, prob)
	return v + 3 + (8 << uint(cat))
}

// A block's coefficients from position `n`, dequantized into `out`:
// returns where they ended (16 if at the last).
@(private)
get_coeffs :: proc(br: ^Bool_Reader, probs: ^[8][3][11]u8, ctx: int, dq: [2]int, n0: int, out: []i16) -> int {
	n := n0
	p := &probs[BANDS[n]][ctx]
	for ; n < 16; n += 1 {
		if get_bit(br, p[0]) == 0 do return n // the last non-zero one was before
		for get_bit(br, p[1]) == 0 { // a zero
			n += 1
			if n == 16 do return 16
			p = &probs[BANDS[n]][0]
		}
		next := &probs[BANDS[n + 1]]
		v: int
		if get_bit(br, p[2]) == 0 {
			v = 1
			p = &next[1]
		} else {
			v = get_large_value(br, p)
			p = &next[2]
		}
		out[ZIGZAG[n]] = i16(get_signed(br, v) * dq[min(n, 1)])
	}
	return 16
}

@(private)
nz_code_bits :: #force_inline proc(nz_coeffs: u32, nz: int, dc_nz: bool) -> u32 {
	return nz_coeffs << 2 | (3 if nz > 3 else 2 if nz > 1 else u32(dc_nz))
}

// Parses a macroblock's coefficients; returns whether they are all zero.
@(private)
parse_residuals :: proc(dec: ^Lossy, mb: ^Macroblock, mb_x: int, br: ^Bool_Reader) -> bool {
	q := &dec.dqm[mb.segment]
	mb.coeffs = {}
	dst := mb.coeffs[:]
	first: int
	ac: ^[8][3][11]u8
	if !mb.is_i4x4 {
		dc: [16]i16
		ctx := int(dec.nz_dc_t[mb_x] + dec.nz_dc_l)
		nz := get_coeffs(br, &dec.probs[1], ctx, q.y2, 0, dc[:])
		dec.nz_dc_t[mb_x] = u8(nz > 0)
		dec.nz_dc_l = u8(nz > 0)
		if nz > 1 {
			transform_wht(&dc, dst)
		} else {
			dc0 := i16((int(dc[0]) + 3) >> 3)
			for i := 0; i < 256; i += 16 do dst[i] = dc0
		}
		first = 1
		ac = &dec.probs[0]
	} else {
		ac = &dec.probs[3]
	}
	non_zero_y, non_zero_uv: u32
	tnz := dec.nz_t[mb_x] & 0x0f
	lnz := dec.nz_l & 0x0f
	for _ in 0 ..< 4 {
		l := lnz & 1
		nz_coeffs: u32
		for _ in 0 ..< 4 {
			ctx := int(l + (tnz & 1))
			nz := get_coeffs(br, ac, ctx, q.y1, first, dst)
			l = u8(nz > first)
			tnz = tnz >> 1 | l << 7
			nz_coeffs = nz_code_bits(nz_coeffs, nz, dst[0] != 0)
			dst = dst[16:]
		}
		tnz >>= 4
		lnz = lnz >> 1 | l << 7
		non_zero_y = non_zero_y << 8 | nz_coeffs
	}
	out_t_nz := u32(tnz)
	out_l_nz := u32(lnz >> 4)
	for ch := uint(0); ch < 4; ch += 2 {
		nz_coeffs: u32
		tnz = dec.nz_t[mb_x] >> (4 + ch)
		lnz = dec.nz_l >> (4 + ch)
		for _ in 0 ..< 2 {
			l := lnz & 1
			for _ in 0 ..< 2 {
				ctx := int(l + (tnz & 1))
				nz := get_coeffs(br, &dec.probs[2], ctx, q.uv, 0, dst)
				l = u8(nz > 0)
				tnz = tnz >> 1 | l << 3
				nz_coeffs = nz_code_bits(nz_coeffs, nz, dst[0] != 0)
				dst = dst[16:]
			}
			tnz >>= 2
			lnz = lnz >> 1 | l << 5
		}
		non_zero_uv |= nz_coeffs << (4 * ch)
		out_t_nz |= u32(tnz) << 4 << ch
		out_l_nz |= u32(lnz & 0xf0) << ch
	}
	dec.nz_t[mb_x] = u8(out_t_nz)
	dec.nz_l = u8(out_l_nz)
	mb.non_zero_y, mb.non_zero_uv = non_zero_y, non_zero_uv
	return non_zero_y | non_zero_uv == 0
}

// Reconstruction works in a buffer of rows BPS wide: the macroblock's Y,
// U and V with the samples above and left of each.
@(private)
BPS :: 32
@(private)
Y_OFF :: BPS * 1 + 8
@(private)
U_OFF :: Y_OFF + BPS * 16 + BPS
@(private)
V_OFF :: U_OFF + 16
@(private)
YUV_SIZE :: BPS * 17 + BPS * 9

@(private)
SCAN := [16]int {
	0 + 0 * BPS, 4 + 0 * BPS, 8 + 0 * BPS, 12 + 0 * BPS,
	0 + 4 * BPS, 4 + 4 * BPS, 8 + 4 * BPS, 12 + 4 * BPS,
	0 + 8 * BPS, 4 + 8 * BPS, 8 + 8 * BPS, 12 + 8 * BPS,
	0 + 12 * BPS, 4 + 12 * BPS, 8 + 12 * BPS, 12 + 12 * BPS,
}

@(private)
check_mode :: proc(mb_x, mb_y: int, mode: u8) -> u8 {
	if mode != B_DC_PRED do return mode
	if mb_x == 0 do return DC_NOTOPLEFT if mb_y == 0 else DC_NOLEFT
	return DC_NOTOP if mb_y == 0 else DC_PRED
}

// Predicts and reconstructs a macroblock into the planes, from the
// unfiltered samples around it (as libwebp's ReconstructRow).
@(private)
reconstruct :: proc(dec: ^Lossy, mb: ^Macroblock, mb_x, mb_y: int) {
	ws: [YUV_SIZE]u8
	b := ws[:]
	ys, uvs := dec.y_stride, dec.uv_stride
	y0, uv0 := mb_y * 16 * ys + mb_x * 16, mb_y * 8 * uvs + mb_x * 8
	// Left samples: 129 at the image's left edge.
	for j in 0 ..< 16 do b[Y_OFF + j * BPS - 1] = 129 if mb_x == 0 else dec.y[y0 + j * ys - 1]
	for j in 0 ..< 8 {
		b[U_OFF + j * BPS - 1] = 129 if mb_x == 0 else dec.u[uv0 + j * uvs - 1]
		b[V_OFF + j * BPS - 1] = 129 if mb_x == 0 else dec.v[uv0 + j * uvs - 1]
	}
	// Above (and above left, and above right): 127 at the top edge.
	if mb_y == 0 {
		for k in -1 ..< 20 do b[Y_OFF - BPS + k] = 127
		for k in -1 ..< 8 {
			b[U_OFF - BPS + k] = 127
			b[V_OFF - BPS + k] = 127
		}
	} else {
		copy(b[Y_OFF - BPS:][:16], dec.y[y0 - ys:][:16])
		copy(b[U_OFF - BPS:][:8], dec.u[uv0 - uvs:][:8])
		copy(b[V_OFF - BPS:][:8], dec.v[uv0 - uvs:][:8])
		if mb_x == 0 {
			b[Y_OFF - BPS - 1], b[U_OFF - BPS - 1], b[V_OFF - BPS - 1] = 129, 129, 129
		} else {
			b[Y_OFF - BPS - 1] = dec.y[y0 - ys - 1]
			b[U_OFF - BPS - 1] = dec.u[uv0 - uvs - 1]
			b[V_OFF - BPS - 1] = dec.v[uv0 - uvs - 1]
		}
		// Above right: the next macroblock's, or this one's last sample
		// repeated at the right edge.
		for k in 16 ..< 20 do b[Y_OFF - BPS + k] = dec.y[y0 - ys + k] if mb_x < dec.mb_w - 1 else dec.y[y0 - ys + 15]
	}
	coeffs := mb.coeffs[:]
	bits := mb.non_zero_y
	if mb.is_i4x4 {
		// The 4×4 blocks of the right column below the first take the
		// macroblock's above right samples too.
		tr := Y_OFF - BPS + 16
		for k in 1 ..= 3 do copy(b[tr + 4 * k * BPS:][:4], b[tr:][:4])
		for n in 0 ..< 16 {
			dst := Y_OFF + SCAN[n]
			pred_luma4(b, dst, mb.imodes[n])
			do_transform(bits, coeffs[n * 16:], b, dst)
			bits <<= 2
		}
	} else {
		pred_luma16(b, Y_OFF, check_mode(mb_x, mb_y, mb.imodes[0]))
		if bits != 0 {
			for n in 0 ..< 16 {
				do_transform(bits, coeffs[n * 16:], b, Y_OFF + SCAN[n])
				bits <<= 2
			}
		}
	}
	uvmode := check_mode(mb_x, mb_y, mb.uvmode)
	pred_chroma8(b, U_OFF, uvmode)
	pred_chroma8(b, V_OFF, uvmode)
	do_uv_transform(mb.non_zero_uv, coeffs[16 * 16:], b, U_OFF)
	do_uv_transform(mb.non_zero_uv >> 8, coeffs[20 * 16:], b, V_OFF)
	for j in 0 ..< 16 do copy(dec.y[y0 + j * ys:][:16], b[Y_OFF + j * BPS:][:16])
	for j in 0 ..< 8 {
		copy(dec.u[uv0 + j * uvs:][:8], b[U_OFF + j * BPS:][:8])
		copy(dec.v[uv0 + j * uvs:][:8], b[V_OFF + j * BPS:][:8])
	}
}

@(private)
clip_8b :: #force_inline proc(v: int) -> u8 {
	return u8(clamp(v, 0, 255))
}

@(private)
mul1 :: #force_inline proc(a: int) -> int {return ((a * 20091) >> 16) + a}
@(private)
mul2 :: #force_inline proc(a: int) -> int {return (a * 35468) >> 16}

@(private)
store :: #force_inline proc(b: []u8, dst, x, y, v: int) {
	p := dst + x + y * BPS
	b[p] = clip_8b(int(b[p]) + (v >> 3))
}

@(private)
transform_one :: proc(src: []i16, b: []u8, dst: int) {
	tmp: [16]int
	for i in 0 ..< 4 { // vertical pass
		a := int(src[i]) + int(src[8 + i])
		bb := int(src[i]) - int(src[8 + i])
		c := mul2(int(src[4 + i])) - mul1(int(src[12 + i]))
		d := mul1(int(src[4 + i])) + mul2(int(src[12 + i]))
		tmp[4 * i + 0] = a + d
		tmp[4 * i + 1] = bb + c
		tmp[4 * i + 2] = bb - c
		tmp[4 * i + 3] = a - d
	}
	for i in 0 ..< 4 { // horizontal pass
		dc := tmp[i] + 4
		a := dc + tmp[8 + i]
		bb := dc - tmp[8 + i]
		c := mul2(tmp[4 + i]) - mul1(tmp[12 + i])
		d := mul1(tmp[4 + i]) + mul2(tmp[12 + i])
		store(b, dst, 0, i, a + d)
		store(b, dst, 1, i, bb + c)
		store(b, dst, 2, i, bb - c)
		store(b, dst, 3, i, a - d)
	}
}

@(private)
transform_ac3 :: proc(src: []i16, b: []u8, dst: int) {
	a := int(src[0]) + 4
	c4, d4 := mul2(int(src[4])), mul1(int(src[4]))
	c1, d1 := mul2(int(src[1])), mul1(int(src[1]))
	row :: #force_inline proc(b: []u8, dst, y, dc, d, c: int) {
		store(b, dst, 0, y, dc + d)
		store(b, dst, 1, y, dc + c)
		store(b, dst, 2, y, dc - c)
		store(b, dst, 3, y, dc - d)
	}
	row(b, dst, 0, a + d4, d1, c1)
	row(b, dst, 1, a + c4, d1, c1)
	row(b, dst, 2, a - c4, d1, c1)
	row(b, dst, 3, a - d4, d1, c1)
}

@(private)
transform_dc :: proc(src: []i16, b: []u8, dst: int) {
	dc := int(src[0]) + 4
	for j in 0 ..< 4 do for i in 0 ..< 4 do store(b, dst, i, j, dc)
}

@(private)
do_transform :: proc(bits: u32, src: []i16, b: []u8, dst: int) {
	switch bits >> 30 {
	case 3: transform_one(src, b, dst)
	case 2: transform_ac3(src, b, dst)
	case 1: transform_dc(src, b, dst)
	}
}

@(private)
do_uv_transform :: proc(bits: u32, src: []i16, b: []u8, dst: int) {
	if bits & 0xff == 0 do return
	if bits & 0xaa != 0 { // an AC coefficient somewhere
		transform_one(src, b, dst)
		transform_one(src[16:], b, dst + 4)
		transform_one(src[32:], b, dst + 4 * BPS)
		transform_one(src[48:], b, dst + 4 * BPS + 4)
	} else {
		for k in 0 ..< 4 do if src[16 * k] != 0 do transform_dc(src[16 * k:], b, dst + (k & 1) * 4 + (k >> 1) * 4 * BPS)
	}
}

@(private)
transform_wht :: proc(src: ^[16]i16, out: []i16) {
	tmp: [16]int
	for i in 0 ..< 4 {
		a0 := int(src[0 + i]) + int(src[12 + i])
		a1 := int(src[4 + i]) + int(src[8 + i])
		a2 := int(src[4 + i]) - int(src[8 + i])
		a3 := int(src[0 + i]) - int(src[12 + i])
		tmp[0 + i] = a0 + a1
		tmp[8 + i] = a0 - a1
		tmp[4 + i] = a3 + a2
		tmp[12 + i] = a3 - a2
	}
	for i in 0 ..< 4 {
		dc := tmp[0 + i * 4] + 3
		a0 := dc + tmp[3 + i * 4]
		a1 := tmp[1 + i * 4] + tmp[2 + i * 4]
		a2 := tmp[1 + i * 4] - tmp[2 + i * 4]
		a3 := dc - tmp[3 + i * 4]
		o := 64 * i
		out[o + 0] = i16((a0 + a1) >> 3)
		out[o + 16] = i16((a3 + a2) >> 3)
		out[o + 32] = i16((a0 - a1) >> 3)
		out[o + 48] = i16((a3 - a2) >> 3)
	}
}

// Predictors, on the reconstruction buffer at `dst`.
@(private)
true_motion :: proc(b: []u8, dst, size: int) {
	top := dst - BPS
	for y in 0 ..< size {
		row := dst + y * BPS
		base := int(b[row - 1]) - int(b[top - 1])
		for x in 0 ..< size do b[row + x] = clip_8b(base + int(b[top + x]))
	}
}

@(private)
fill_block :: proc(b: []u8, dst, size: int, v: u8) {
	for j in 0 ..< size do for i in 0 ..< size do b[dst + j * BPS + i] = v
}

@(private)
pred_luma16 :: proc(b: []u8, dst: int, mode: u8) {
	switch mode {
	case DC_PRED:
		dc := 16
		for j in 0 ..< 16 do dc += int(b[dst - 1 + j * BPS]) + int(b[dst + j - BPS])
		fill_block(b, dst, 16, u8(dc >> 5))
	case TM_PRED: true_motion(b, dst, 16)
	case V_PRED:  for j in 0 ..< 16 do copy(b[dst + j * BPS:][:16], b[dst - BPS:][:16])
	case H_PRED:  for j in 0 ..< 16 do for i in 0 ..< 16 do b[dst + j * BPS + i] = b[dst + j * BPS - 1]
	case DC_NOTOP:
		dc := 8
		for j in 0 ..< 16 do dc += int(b[dst - 1 + j * BPS])
		fill_block(b, dst, 16, u8(dc >> 4))
	case DC_NOLEFT:
		dc := 8
		for i in 0 ..< 16 do dc += int(b[dst + i - BPS])
		fill_block(b, dst, 16, u8(dc >> 4))
	case: fill_block(b, dst, 16, 0x80)
	}
}

@(private)
pred_chroma8 :: proc(b: []u8, dst: int, mode: u8) {
	switch mode {
	case DC_PRED:
		dc := 8
		for i in 0 ..< 8 do dc += int(b[dst + i - BPS]) + int(b[dst - 1 + i * BPS])
		fill_block(b, dst, 8, u8(dc >> 4))
	case TM_PRED: true_motion(b, dst, 8)
	case V_PRED:  for j in 0 ..< 8 do copy(b[dst + j * BPS:][:8], b[dst - BPS:][:8])
	case H_PRED:  for j in 0 ..< 8 do for i in 0 ..< 8 do b[dst + j * BPS + i] = b[dst + j * BPS - 1]
	case DC_NOTOP:
		dc := 4
		for i in 0 ..< 8 do dc += int(b[dst - 1 + i * BPS])
		fill_block(b, dst, 8, u8(dc >> 3))
	case DC_NOLEFT:
		dc := 4
		for i in 0 ..< 8 do dc += int(b[dst + i - BPS])
		fill_block(b, dst, 8, u8(dc >> 3))
	case: fill_block(b, dst, 8, 0x80)
	}
}

@(private)
avg3 :: #force_inline proc(a, b, c: int) -> u8 {return u8((a + 2 * b + c + 2) >> 2)}
@(private)
avg2 :: #force_inline proc(a, b: int) -> u8 {return u8((a + b + 1) >> 1)}

@(private)
pred_luma4 :: proc(b: []u8, dst: int, mode: u8) {
	at :: #force_inline proc(b: []u8, p: int) -> int {return int(b[p])}
	top := dst - BPS
	// Above: A..H (H the fourth above right), X above left; left: I..L.
	A, B, C, D := at(b, top), at(b, top + 1), at(b, top + 2), at(b, top + 3)
	E, F, G, H := at(b, top + 4), at(b, top + 5), at(b, top + 6), at(b, top + 7)
	X := at(b, top - 1)
	I, J, K, L := at(b, dst - 1), at(b, dst - 1 + BPS), at(b, dst - 1 + 2 * BPS), at(b, dst - 1 + 3 * BPS)
	set :: #force_inline proc(b: []u8, dst, x, y: int, v: u8) {b[dst + x + y * BPS] = v}
	switch mode {
	case B_DC_PRED:
		dc := 4
		for i in 0 ..< 4 do dc += at(b, top + i) + at(b, dst - 1 + i * BPS)
		fill_block(b, dst, 4, u8(dc >> 3))
	case B_TM_PRED: true_motion(b, dst, 4)
	case B_VE_PRED:
		vals := [4]u8{avg3(X, A, B), avg3(A, B, C), avg3(B, C, D), avg3(C, D, E)}
		for j in 0 ..< 4 do copy(b[dst + j * BPS:][:4], vals[:])
	case B_HE_PRED:
		rows := [4]u8{avg3(X, I, J), avg3(I, J, K), avg3(J, K, L), avg3(K, L, L)}
		for j in 0 ..< 4 do for i in 0 ..< 4 do set(b, dst, i, j, rows[j])
	case B_RD_PRED:
		set(b, dst, 0, 3, avg3(J, K, L))
		v := avg3(I, J, K); set(b, dst, 1, 3, v); set(b, dst, 0, 2, v)
		v = avg3(X, I, J); set(b, dst, 2, 3, v); set(b, dst, 1, 2, v); set(b, dst, 0, 1, v)
		v = avg3(A, X, I); set(b, dst, 3, 3, v); set(b, dst, 2, 2, v); set(b, dst, 1, 1, v); set(b, dst, 0, 0, v)
		v = avg3(B, A, X); set(b, dst, 3, 2, v); set(b, dst, 2, 1, v); set(b, dst, 1, 0, v)
		v = avg3(C, B, A); set(b, dst, 3, 1, v); set(b, dst, 2, 0, v)
		set(b, dst, 3, 0, avg3(D, C, B))
	case B_LD_PRED:
		set(b, dst, 0, 0, avg3(A, B, C))
		v := avg3(B, C, D); set(b, dst, 1, 0, v); set(b, dst, 0, 1, v)
		v = avg3(C, D, E); set(b, dst, 2, 0, v); set(b, dst, 1, 1, v); set(b, dst, 0, 2, v)
		v = avg3(D, E, F); set(b, dst, 3, 0, v); set(b, dst, 2, 1, v); set(b, dst, 1, 2, v); set(b, dst, 0, 3, v)
		v = avg3(E, F, G); set(b, dst, 3, 1, v); set(b, dst, 2, 2, v); set(b, dst, 1, 3, v)
		v = avg3(F, G, H); set(b, dst, 3, 2, v); set(b, dst, 2, 3, v)
		set(b, dst, 3, 3, avg3(G, H, H))
	case B_VR_PRED:
		v := avg2(X, A); set(b, dst, 0, 0, v); set(b, dst, 1, 2, v)
		v = avg2(A, B); set(b, dst, 1, 0, v); set(b, dst, 2, 2, v)
		v = avg2(B, C); set(b, dst, 2, 0, v); set(b, dst, 3, 2, v)
		set(b, dst, 3, 0, avg2(C, D))
		set(b, dst, 0, 3, avg3(K, J, I))
		set(b, dst, 0, 2, avg3(J, I, X))
		v = avg3(I, X, A); set(b, dst, 0, 1, v); set(b, dst, 1, 3, v)
		v = avg3(X, A, B); set(b, dst, 1, 1, v); set(b, dst, 2, 3, v)
		v = avg3(A, B, C); set(b, dst, 2, 1, v); set(b, dst, 3, 3, v)
		set(b, dst, 3, 1, avg3(B, C, D))
	case B_VL_PRED:
		set(b, dst, 0, 0, avg2(A, B))
		v := avg2(B, C); set(b, dst, 1, 0, v); set(b, dst, 0, 2, v)
		v = avg2(C, D); set(b, dst, 2, 0, v); set(b, dst, 1, 2, v)
		v = avg2(D, E); set(b, dst, 3, 0, v); set(b, dst, 2, 2, v)
		set(b, dst, 0, 1, avg3(A, B, C))
		v = avg3(B, C, D); set(b, dst, 1, 1, v); set(b, dst, 0, 3, v)
		v = avg3(C, D, E); set(b, dst, 2, 1, v); set(b, dst, 1, 3, v)
		v = avg3(D, E, F); set(b, dst, 3, 1, v); set(b, dst, 2, 3, v)
		set(b, dst, 3, 2, avg3(E, F, G))
		set(b, dst, 3, 3, avg3(F, G, H))
	case B_HD_PRED:
		v := avg2(I, X); set(b, dst, 0, 0, v); set(b, dst, 2, 1, v)
		v = avg2(J, I); set(b, dst, 0, 1, v); set(b, dst, 2, 2, v)
		v = avg2(K, J); set(b, dst, 0, 2, v); set(b, dst, 2, 3, v)
		set(b, dst, 0, 3, avg2(L, K))
		set(b, dst, 3, 0, avg3(A, B, C))
		set(b, dst, 2, 0, avg3(X, A, B))
		v = avg3(I, X, A); set(b, dst, 1, 0, v); set(b, dst, 3, 1, v)
		v = avg3(J, I, X); set(b, dst, 1, 1, v); set(b, dst, 3, 2, v)
		v = avg3(K, J, I); set(b, dst, 1, 2, v); set(b, dst, 3, 3, v)
		set(b, dst, 1, 3, avg3(L, K, J))
	case: // B_HU_PRED
		set(b, dst, 0, 0, avg2(I, J))
		v := avg2(J, K); set(b, dst, 2, 0, v); set(b, dst, 0, 1, v)
		v = avg2(K, L); set(b, dst, 2, 1, v); set(b, dst, 0, 2, v)
		set(b, dst, 1, 0, avg3(I, J, K))
		v = avg3(J, K, L); set(b, dst, 3, 0, v); set(b, dst, 1, 1, v)
		v = avg3(K, L, L); set(b, dst, 3, 1, v); set(b, dst, 1, 2, v)
		for p in ([6][2]int{{3, 2}, {2, 2}, {0, 3}, {1, 3}, {2, 3}, {3, 3}}) do set(b, dst, p[0], p[1], u8(L))
	}
}

// The loop filter, on the planes.
@(private)
do_filter2 :: proc(p: []u8, at, step: int) {
	p1, p0, q0, q1 := int(p[at - 2 * step]), int(p[at - step]), int(p[at]), int(p[at + step])
	a := 3 * (q0 - p0) + clamp(p1 - q1, -128, 127)
	a1 := clamp((a + 4) >> 3, -16, 15)
	a2 := clamp((a + 3) >> 3, -16, 15)
	p[at - step] = clip_8b(p0 + a2)
	p[at] = clip_8b(q0 - a1)
}

@(private)
do_filter4 :: proc(p: []u8, at, step: int) {
	p1, p0, q0, q1 := int(p[at - 2 * step]), int(p[at - step]), int(p[at]), int(p[at + step])
	a := 3 * (q0 - p0)
	a1 := clamp((a + 4) >> 3, -16, 15)
	a2 := clamp((a + 3) >> 3, -16, 15)
	a3 := (a1 + 1) >> 1
	p[at - 2 * step] = clip_8b(p1 + a3)
	p[at - step] = clip_8b(p0 + a2)
	p[at] = clip_8b(q0 - a1)
	p[at + step] = clip_8b(q1 - a3)
}

@(private)
do_filter6 :: proc(p: []u8, at, step: int) {
	p2, p1, p0 := int(p[at - 3 * step]), int(p[at - 2 * step]), int(p[at - step])
	q0, q1, q2 := int(p[at]), int(p[at + step]), int(p[at + 2 * step])
	a := clamp(3 * (q0 - p0) + clamp(p1 - q1, -128, 127), -128, 127)
	a1 := (27 * a + 63) >> 7
	a2 := (18 * a + 63) >> 7
	a3 := (9 * a + 63) >> 7
	p[at - 3 * step] = clip_8b(p2 + a3)
	p[at - 2 * step] = clip_8b(p1 + a2)
	p[at - step] = clip_8b(p0 + a1)
	p[at] = clip_8b(q0 - a1)
	p[at + step] = clip_8b(q1 - a2)
	p[at + 2 * step] = clip_8b(q2 - a3)
}

@(private)
hev :: proc(p: []u8, at, step, thresh: int) -> bool {
	p1, p0, q0, q1 := int(p[at - 2 * step]), int(p[at - step]), int(p[at]), int(p[at + step])
	return abs(p1 - p0) > thresh || abs(q1 - q0) > thresh
}

@(private)
needs_filter :: proc(p: []u8, at, step, t: int) -> bool {
	p1, p0, q0, q1 := int(p[at - 2 * step]), int(p[at - step]), int(p[at]), int(p[at + step])
	return 4 * abs(p0 - q0) + abs(p1 - q1) <= t
}

@(private)
needs_filter2 :: proc(p: []u8, at, step, t, it: int) -> bool {
	p3, p2, p1, p0 := int(p[at - 4 * step]), int(p[at - 3 * step]), int(p[at - 2 * step]), int(p[at - step])
	q0, q1, q2, q3 := int(p[at]), int(p[at + step]), int(p[at + 2 * step]), int(p[at + 3 * step])
	if 4 * abs(p0 - q0) + abs(p1 - q1) > t do return false
	return abs(p3 - p2) <= it && abs(p2 - p1) <= it && abs(p1 - p0) <= it && abs(q3 - q2) <= it && abs(q2 - q1) <= it && abs(q1 - q0) <= it
}

// The simple filter across an edge of 16 samples at `at`: `step` across
// it, `along` from one sample to the next.
@(private)
simple_filter :: proc(p: []u8, at, step, along, thresh: int) {
	thresh2 := 2 * thresh + 1
	for i in 0 ..< 16 do if needs_filter(p, at + i * along, step, thresh2) do do_filter2(p, at + i * along, step)
}

// The normal filter across an edge of `size` samples: the macroblock
// edge's (`mb`) or an inner edge's.
@(private)
filter_loop :: proc(p: []u8, at, step, along, size, thresh, ithresh, hev_thresh: int, mb: bool) {
	thresh2 := 2 * thresh + 1
	for i in 0 ..< size {
		q := at + i * along
		if !needs_filter2(p, q, step, thresh2, ithresh) do continue
		if hev(p, q, step, hev_thresh) do do_filter2(p, q, step)
		else if mb do do_filter6(p, q, step)
		else do do_filter4(p, q, step)
	}
}

@(private)
filter_mb :: proc(dec: ^Lossy, mb_x, mb_y: int) {
	f := dec.finfo[mb_y * dec.mb_w + mb_x]
	limit, ilevel, hev_t := int(f.limit), int(f.ilevel), int(f.hev)
	if limit == 0 do return
	ys := dec.y_stride
	y0 := mb_y * 16 * ys + mb_x * 16
	if dec.filter_type == 1 {
		if mb_x > 0 do simple_filter(dec.y, y0, 1, ys, limit + 4)
		if f.inner do for k in 1 ..= 3 do simple_filter(dec.y, y0 + 4 * k, 1, ys, limit)
		if mb_y > 0 do simple_filter(dec.y, y0, ys, 1, limit + 4)
		if f.inner do for k in 1 ..= 3 do simple_filter(dec.y, y0 + 4 * k * ys, ys, 1, limit)
		return
	}
	uvs := dec.uv_stride
	uv0 := mb_y * 8 * uvs + mb_x * 8
	if mb_x > 0 {
		filter_loop(dec.y, y0, 1, ys, 16, limit + 4, ilevel, hev_t, true)
		filter_loop(dec.u, uv0, 1, uvs, 8, limit + 4, ilevel, hev_t, true)
		filter_loop(dec.v, uv0, 1, uvs, 8, limit + 4, ilevel, hev_t, true)
	}
	if f.inner {
		for k in 1 ..= 3 do filter_loop(dec.y, y0 + 4 * k, 1, ys, 16, limit, ilevel, hev_t, false)
		filter_loop(dec.u, uv0 + 4, 1, uvs, 8, limit, ilevel, hev_t, false)
		filter_loop(dec.v, uv0 + 4, 1, uvs, 8, limit, ilevel, hev_t, false)
	}
	if mb_y > 0 {
		filter_loop(dec.y, y0, ys, 1, 16, limit + 4, ilevel, hev_t, true)
		filter_loop(dec.u, uv0, uvs, 1, 8, limit + 4, ilevel, hev_t, true)
		filter_loop(dec.v, uv0, uvs, 1, 8, limit + 4, ilevel, hev_t, true)
	}
	if f.inner {
		for k in 1 ..= 3 do filter_loop(dec.y, y0 + 4 * k * ys, ys, 1, 16, limit, ilevel, hev_t, false)
		filter_loop(dec.u, uv0 + 4 * uvs, uvs, 1, 8, limit, ilevel, hev_t, false)
		filter_loop(dec.v, uv0 + 4 * uvs, uvs, 1, 8, limit, ilevel, hev_t, false)
	}
}

// YUV to RGB as libwebp does (14-bit fixed point; src/dsp/yuv.h).
@(private)
yuv_to_rgb :: #force_inline proc(y, u, v: int, out: []u8) {
	mult_hi :: #force_inline proc(v, c: int) -> int {return (v * c) >> 8}
	clip8 :: #force_inline proc(v: int) -> u8 {
		YUV_MASK2 :: (256 << 6) - 1
		return u8(v >> 6) if v & ~int(YUV_MASK2) == 0 else 0 if v < 0 else 255
	}
	out[0] = clip8(mult_hi(y, 19077) + mult_hi(v, 26149) - 14234)
	out[1] = clip8(mult_hi(y, 19077) - mult_hi(u, 6419) - mult_hi(v, 13320) + 8708)
	out[2] = clip8(mult_hi(y, 19077) + mult_hi(u, 33050) - 17685)
}

// Two rows of RGBA from their Y rows and the chroma rows around them
// (libwebp's UpsampleRgbaLinePair: each chroma sample weighed 9:3:3:1
// with its neighbors). `bottom` may be nil.
@(private)
upsample_pair :: proc(top_y, bottom_y, top_u, top_v, cur_u, cur_v: []u8, top_dst, bottom_dst: []u8, w: int) {
	load :: #force_inline proc(u, v: u8) -> u32 {return u32(u) | u32(v) << 16}
	put :: #force_inline proc(y: u8, uv: u32, dst: []u8) {yuv_to_rgb(int(y), int(uv & 0xff), int(uv >> 16), dst)}
	last_pair := (w - 1) >> 1
	tl := load(top_u[0], top_v[0])
	l := load(cur_u[0], cur_v[0])
	put(top_y[0], (3 * tl + l + 0x00020002) >> 2, top_dst)
	if bottom_y != nil do put(bottom_y[0], (3 * l + tl + 0x00020002) >> 2, bottom_dst)
	for x in 1 ..= last_pair {
		t := load(top_u[x], top_v[x])
		uv := load(cur_u[x], cur_v[x])
		avg := tl + t + l + uv + 0x00080008
		diag_12 := (avg + 2 * (t + l)) >> 3
		diag_03 := (avg + 2 * (tl + uv)) >> 3
		put(top_y[2 * x - 1], (diag_12 + tl) >> 1, top_dst[(2 * x - 1) * 4:])
		put(top_y[2 * x], (diag_03 + t) >> 1, top_dst[2 * x * 4:])
		if bottom_y != nil {
			put(bottom_y[2 * x - 1], (diag_03 + l) >> 1, bottom_dst[(2 * x - 1) * 4:])
			put(bottom_y[2 * x], (diag_12 + uv) >> 1, bottom_dst[2 * x * 4:])
		}
		tl, l = t, uv
	}
	if w & 1 == 0 {
		put(top_y[w - 1], (3 * tl + l + 0x00020002) >> 2, top_dst[(w - 1) * 4:])
		if bottom_y != nil do put(bottom_y[w - 1], (3 * l + tl + 0x00020002) >> 2, bottom_dst[(w - 1) * 4:])
	}
}

// The frame's pixels as RGBA (alpha 255) into `out` (w × h × 4 bytes).
@(private)
vp8_to_rgba :: proc(dec: ^Lossy, out: []u8) {
	w, h := dec.w, dec.h
	ys, uvs := dec.y_stride, dec.uv_stride
	row :: #force_inline proc(p: []u8, stride, y: int) -> []u8 {return p[y * stride:]}
	dst :: #force_inline proc(out: []u8, w, y: int) -> []u8 {return out[y * w * 4:][:w * 4]}
	upsample_pair(row(dec.y, ys, 0), nil, dec.u, dec.v, dec.u, dec.v, dst(out, w, 0), nil, w)
	y := 0
	for ; y + 2 < h; y += 2 {
		k := y / 2
		upsample_pair(row(dec.y, ys, y + 1), row(dec.y, ys, y + 2), row(dec.u, uvs, k), row(dec.v, uvs, k), row(dec.u, uvs, k + 1), row(dec.v, uvs, k + 1), dst(out, w, y + 1), dst(out, w, y + 2), w)
	}
	if h & 1 == 0 {
		k := y / 2
		upsample_pair(row(dec.y, ys, y + 1), nil, row(dec.u, uvs, k), row(dec.v, uvs, k), row(dec.u, uvs, k), row(dec.v, uvs, k), dst(out, w, y + 1), nil, w)
	}
	for k := 3; k < len(out); k += 4 do out[k] = 255
}

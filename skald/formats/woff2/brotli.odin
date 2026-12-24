package skald_woff2

import "base:runtime"
import prefix "../prefix"

// Brotli (RFC 7932), decompressed whole into a buffer of the size the
// caller expects (WOFF2's tables are one Brotli stream of a known size).
// A damaged or hostile stream fails, never reads or writes out of bounds.

@(private)
Brotli :: struct {
	r:        prefix.Bit_Reader,
	out:      []u8,
	pos:      int,
	window:   int, // the largest backward distance
	last:     [4]int, // the last distances, the latest first
	alloc:    runtime.Allocator,
}

// A block category's state: its block types and the codes that switch them.
@(private)
Block_Category :: struct {
	ntypes:     int,
	type_code:  prefix.Code,
	count_code: prefix.Code,
	type:       int,
	count:      int,
	ring:       [2]int, // the type before the current one, and the current one
}

@(private)
INSERT_BASE := [24]u32{0, 1, 2, 3, 4, 5, 6, 8, 10, 14, 18, 26, 34, 50, 66, 98, 130, 194, 322, 578, 1090, 2114, 6210, 22594}
@(private)
INSERT_EXTRA := [24]u8{0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 7, 8, 9, 10, 12, 14, 24}
@(private)
COPY_BASE := [24]u32{2, 3, 4, 5, 6, 7, 8, 9, 10, 12, 14, 18, 22, 30, 38, 54, 70, 102, 134, 198, 326, 582, 1094, 2118}
@(private)
COPY_EXTRA := [24]u8{0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 7, 8, 9, 10, 24}
// The insert and copy length codes' first values in each 64 commands.
@(private)
CELL_INSERT := [11]u8{0, 0, 0, 0, 8, 8, 0, 16, 8, 16, 16}
@(private)
CELL_COPY := [11]u8{0, 8, 0, 8, 0, 8, 16, 0, 16, 8, 16}
@(private)
BLOCK_COUNT_BASE := [26]u32{1, 5, 9, 13, 17, 25, 33, 41, 49, 65, 81, 97, 113, 145, 177, 209, 241, 305, 369, 497, 753, 1265, 2289, 4337, 8433, 16625}
@(private)
BLOCK_COUNT_EXTRA := [26]u8{2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 6, 6, 7, 8, 9, 10, 11, 12, 13, 24}
@(private)
CODE_LENGTH_ORDER := [18]u8{1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15}

// Literal context lookups (section 7.1).
@(private)
LUT0 := [256]u8 {
	0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 4, 0, 0, 4, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	8, 12, 16, 12, 12, 20, 12, 16, 24, 28, 12, 12, 32, 12, 36, 12,
	44, 44, 44, 44, 44, 44, 44, 44, 44, 44, 32, 32, 24, 40, 28, 12,
	12, 48, 52, 52, 52, 48, 52, 52, 52, 48, 52, 52, 52, 52, 52, 48,
	52, 52, 52, 52, 52, 48, 52, 52, 52, 52, 52, 24, 12, 28, 12, 12,
	12, 56, 60, 60, 60, 56, 60, 60, 60, 56, 60, 60, 60, 60, 60, 56,
	60, 60, 60, 60, 60, 56, 60, 60, 60, 60, 60, 24, 12, 28, 12, 0,
	0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
	0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
	0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
	0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
	2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3,
	2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3,
	2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3,
	2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3,
}

// The second lookup, by ranges of p2: 0 up to space, 1 punctuation, 2
// digits and capitals, 3 small letters, 0 above 127 but 2 for 224 on.
@(private)
lut1 :: #force_inline proc(c: u8) -> u8 {
	switch c {
	case '0' ..= '9':                     return 2
	case 'A' ..= 'Z':                     return 2
	case 'a' ..= 'z':                     return 3
	case 33 ..= 126:                      return 1
	case 224 ..= 255:                     return 2
	}
	return 0
}

// The third: 0, then 1 for 1..15, 2 for 16..63, 3 for 64..127, 4 for
// 128..191, 5 for 192..239, 6 for 240..254, 7 for 255.
@(private)
lut2 :: #force_inline proc(c: u8) -> u8 {
	switch {
	case c == 0:   return 0
	case c < 16:   return 1
	case c < 64:   return 2
	case c < 128:  return 3
	case c < 192:  return 4
	case c < 240:  return 5
	case c < 255:  return 6
	}
	return 7
}

// Decompresses `data` into exactly `size` bytes (made with `allocator`);
// false when the stream is damaged or does not make that many.
brotli_decompress :: proc(data: []u8, size: int, allocator: runtime.Allocator) -> ([]u8, bool) {
	out, err := make([]u8, size, allocator)
	if err != nil do return nil, false
	b := Brotli{r = prefix.reader(data), out = out, last = {4, 11, 15, 16}, alloc = context.temp_allocator}
	if !brotli_stream(&b) || b.pos != size {
		delete(out, allocator)
		return nil, false
	}
	return out, true
}

@(private)
brotli_stream :: proc(b: ^Brotli) -> bool {
	r := &b.r
	// The window size.
	wbits: uint = 16
	if prefix.read(r, 1) == 1 {
		n := uint(prefix.read(r, 3))
		if n != 0 {
			wbits = 17 + n
		} else {
			m := uint(prefix.read(r, 3))
			if m == 1 do return false
			wbits = 8 + m if m != 0 else 17
		}
	}
	b.window = 1 << wbits - 16
	for {
		last := prefix.read(r, 1) == 1
		if last && prefix.read(r, 1) == 1 do return !r.past_end // the last one, empty
		nibbles := prefix.read(r, 2)
		if nibbles == 3 { // metadata, passed over
			if prefix.read(r, 1) != 0 do return false
			nbytes := uint(prefix.read(r, 2))
			skip := 0
			for k in 0 ..< nbytes {
				v := int(prefix.read(r, 8))
				if k + 1 == nbytes && nbytes > 1 && v == 0 do return false
				skip |= v << (8 * k)
			}
			if nbytes > 0 do skip += 1
			at := prefix.align(r)
			if at + skip > len(r.data) do return false
			r^ = prefix.reader(r.data[at + skip:])
			if last do return true
			continue
		}
		nibbles += 4
		mlen := 0
		for k in 0 ..< nibbles {
			v := int(prefix.read(r, 4))
			if k + 1 == nibbles && nibbles > 4 && v == 0 do return false
			mlen |= v << (4 * k)
		}
		mlen += 1
		if mlen > len(b.out) - b.pos do return false
		if !last && prefix.read(r, 1) == 1 { // stored
			at := prefix.align(r)
			if at + mlen > len(r.data) do return false
			copy(b.out[b.pos:], r.data[at:][:mlen])
			b.pos += mlen
			r^ = prefix.reader(r.data[at + mlen:])
			continue
		}
		if !meta_block(b, mlen) do return false
		if r.past_end do return false
		if last do return true
	}
}

// A value of 1..256 coded as NBLTYPES and NTREES are.
@(private)
read_count256 :: proc(r: ^prefix.Bit_Reader) -> int {
	if prefix.read(r, 1) == 0 do return 1
	n := uint(prefix.read(r, 3))
	if n == 0 do return 2
	return 1 << n + 1 + int(prefix.read(r, n))
}

@(private)
read_block_count :: proc(r: ^prefix.Bit_Reader, c: ^prefix.Code) -> int {
	code := prefix.decode(r, c)
	return int(BLOCK_COUNT_BASE[code]) + int(prefix.read(r, uint(BLOCK_COUNT_EXTRA[code])))
}

@(private)
switch_block :: proc(r: ^prefix.Bit_Reader, c: ^Block_Category) {
	code := prefix.decode(r, &c.type_code)
	t := c.ring[0] if code == 0 else c.ring[1] + 1 if code == 1 else code - 2
	if t >= c.ntypes do t -= c.ntypes
	c.ring = {c.ring[1], t}
	c.type = t
	c.count = read_block_count(r, &c.count_code)
}

// A prefix code over `alphabet` symbols (sections 3.4, 3.5).
@(private)
read_prefix_code :: proc(b: ^Brotli, c: ^prefix.Code, alphabet: int) -> bool {
	r := &b.r
	lengths := make([]u8, alphabet, context.temp_allocator)
	kind := prefix.read(r, 2)
	if kind == 1 { // simple: 1 to 4 symbols
		bits: uint
		for (alphabet - 1) >> bits != 0 do bits += 1
		nsym := int(prefix.read(r, 2)) + 1
		syms: [4]int
		for k in 0 ..< nsym {
			s := int(prefix.read(r, bits))
			if s >= alphabet do return false
			for j in 0 ..< k do if syms[j] == s do return false
			syms[k] = s
		}
		switch nsym {
		case 1: lengths[syms[0]] = 1 // one symbol: a code of no bits
		case 2: lengths[syms[0]], lengths[syms[1]] = 1, 1
		case 3: lengths[syms[0]], lengths[syms[1]], lengths[syms[2]] = 1, 2, 2
		case 4:
			if prefix.read(r, 1) == 0 do for s in syms do lengths[s] = 2
			else do lengths[syms[0]], lengths[syms[1]], lengths[syms[2]], lengths[syms[3]] = 1, 2, 3, 3
		}
		return !r.past_end && prefix.build(c, lengths, b.alloc)
	}
	// Complex: the code lengths' own code, then the code lengths.
	cl_lengths: [18]u8
	space, ncodes := 32, 0
	for i in int(kind) ..< 18 {
		// The lengths' fixed code (read from the right: 00, 0111, 011,
		// 10, 01, 1111 for 0 to 5).
		LEN := [16]u8{2, 2, 2, 3, 2, 2, 2, 4, 2, 2, 2, 3, 2, 2, 2, 4}
		VAL := [16]u8{0, 4, 3, 2, 0, 4, 3, 1, 0, 4, 3, 2, 0, 4, 3, 5}
		p := prefix.peek(r, 4)
		prefix.skip(r, uint(LEN[p]))
		v := VAL[p]
		cl_lengths[CODE_LENGTH_ORDER[i]] = v
		if v != 0 {
			space -= 32 >> v
			ncodes += 1
			if space <= 0 do break
		}
	}
	if !(ncodes == 1 || space == 0) do return false
	cl: prefix.Code
	if !prefix.build(&cl, cl_lengths[:], context.temp_allocator) do return false
	sym, prev, repeat, repeat_len := 0, u8(8), 0, u8(0)
	left := 32768
	for sym < alphabet && left > 0 {
		if r.past_end do return false
		code := prefix.decode(r, &cl)
		if code < 16 {
			repeat = 0
			lengths[sym] = u8(code)
			if code != 0 {
				prev = u8(code)
				left -= 32768 >> uint(code)
			}
			sym += 1
			continue
		}
		extra := uint(2 if code == 16 else 3)
		new_len := prev if code == 16 else 0
		delta := int(prefix.read(r, extra))
		if repeat_len != new_len {
			repeat = 0
			repeat_len = new_len
		}
		old := repeat
		if repeat > 0 do repeat = (repeat - 2) << extra
		repeat += delta + 3
		n := repeat - old
		if sym + n > alphabet do return false
		for _ in 0 ..< n {
			lengths[sym] = repeat_len
			sym += 1
		}
		if repeat_len != 0 do left -= n << (15 - uint(repeat_len))
	}
	return left == 0 && !r.past_end && prefix.build(c, lengths, b.alloc)
}

// A context map of `size` entries over `ntrees` codes (section 7.3).
@(private)
read_context_map :: proc(b: ^Brotli, size, ntrees: int) -> ([]u8, bool) {
	r := &b.r
	m := make([]u8, size, context.temp_allocator)
	if ntrees < 2 do return m, true
	rle_max := 0
	if prefix.read(r, 1) == 1 do rle_max = int(prefix.read(r, 4)) + 1
	c: prefix.Code
	if !read_prefix_code(b, &c, ntrees + rle_max) do return nil, false
	for i := 0; i < size; {
		if r.past_end do return nil, false
		code := prefix.decode(r, &c)
		switch {
		case code == 0:
			m[i] = 0
			i += 1
		case code <= rle_max:
			reps := 1 << uint(code) + int(prefix.read(r, uint(code)))
			if i + reps > size do return nil, false
			for _ in 0 ..< reps {
				m[i] = 0
				i += 1
			}
		case:
			m[i] = u8(code - rle_max)
			i += 1
		}
	}
	if prefix.read(r, 1) == 1 { // inverse move to front
		mtf: [256]u8
		for &v, k in mtf do v = u8(k)
		for &v in m {
			index := v
			value := mtf[index]
			v = value
			for ; index > 0; index -= 1 do mtf[index] = mtf[index - 1]
			mtf[0] = value
		}
	}
	return m, true
}

// The block types, block switch codes and first count of a category.
@(private)
read_category :: proc(b: ^Brotli, c: ^Block_Category) -> bool {
	c.ntypes = read_count256(&b.r)
	c.type, c.ring, c.count = 0, {1, 0}, 1 << 24
	if c.ntypes < 2 do return true
	if !read_prefix_code(b, &c.type_code, c.ntypes + 2) do return false
	if !read_prefix_code(b, &c.count_code, 26) do return false
	c.count = read_block_count(&b.r, &c.count_code)
	return true
}

// A compressed meta-block of `mlen` bytes (sections 9.2, 9.3).
@(private)
meta_block :: proc(b: ^Brotli, mlen: int) -> bool {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD() // its codes and maps: a small stream can have many blocks
	r := &b.r
	lit, cmd, dist: Block_Category
	if !read_category(b, &lit) || !read_category(b, &cmd) || !read_category(b, &dist) do return false
	npostfix := uint(prefix.read(r, 2))
	ndirect := int(prefix.read(r, 4)) << npostfix
	modes := make([]u8, lit.ntypes, context.temp_allocator)
	for &m in modes do m = u8(prefix.read(r, 2))
	ntrees_l := read_count256(r)
	cmap_l, ok_l := read_context_map(b, 64 * lit.ntypes, ntrees_l)
	if !ok_l do return false
	ntrees_d := read_count256(r)
	cmap_d, ok_d := read_context_map(b, 4 * dist.ntypes, ntrees_d)
	if !ok_d do return false
	lit_codes := make([]prefix.Code, ntrees_l, context.temp_allocator)
	cmd_codes := make([]prefix.Code, cmd.ntypes, context.temp_allocator)
	dist_codes := make([]prefix.Code, ntrees_d, context.temp_allocator)
	for &c in lit_codes do if !read_prefix_code(b, &c, 256) do return false
	for &c in cmd_codes do if !read_prefix_code(b, &c, 704) do return false
	dist_alphabet := 16 + ndirect + 48 << npostfix
	for &c in dist_codes do if !read_prefix_code(b, &c, dist_alphabet) do return false
	postfix_mask := 1 << npostfix - 1
	end := b.pos + mlen
	out := b.out
	for b.pos < end {
		if r.past_end do return false
		if cmd.count == 0 && cmd.ntypes > 1 do switch_block(r, &cmd)
		cmd.count -= 1
		code := prefix.decode(r, &cmd_codes[cmd.type])
		cell := code >> 6
		icode := int(CELL_INSERT[cell]) + (code >> 3) & 7
		ccode := int(CELL_COPY[cell]) + code & 7
		insert := int(INSERT_BASE[icode]) + int(prefix.read(r, uint(INSERT_EXTRA[icode])))
		copy_len := int(COPY_BASE[ccode]) + int(prefix.read(r, uint(COPY_EXTRA[ccode])))
		if insert > end - b.pos do return false
		for _ in 0 ..< insert {
			if lit.count == 0 && lit.ntypes > 1 do switch_block(r, &lit)
			lit.count -= 1
			p1 := out[b.pos - 1] if b.pos > 0 else 0
			p2 := out[b.pos - 2] if b.pos > 1 else 0
			ctx: u8
			switch modes[lit.type] {
			case 0: ctx = p1 & 0x3f
			case 1: ctx = p1 >> 2
			case 2: ctx = LUT0[p1] | lut1(p2)
			case:   ctx = lut2(p1) << 3 | lut2(p2)
			}
			out[b.pos] = u8(prefix.decode(r, &lit_codes[cmap_l[64 * lit.type + int(ctx)]]))
			b.pos += 1
		}
		if b.pos == end do break // the copy is not used
		distance: int
		code_zero := code < 128 // the last distance again
		dcode := 0
		if !code_zero {
			if dist.count == 0 && dist.ntypes > 1 do switch_block(r, &dist)
			dist.count -= 1
			ctx := copy_len - 2 if copy_len < 5 else 3
			dcode = prefix.decode(r, &dist_codes[cmap_d[4 * dist.type + ctx]])
		}
		switch {
		case dcode < 16:
			SHORT_INDEX := [16]u8{0, 1, 2, 3, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1}
			SHORT_DELTA := [16]i8{0, 0, 0, 0, -1, 1, -2, 2, -3, 3, -1, 1, -2, 2, -3, 3}
			distance = b.last[SHORT_INDEX[dcode]] + int(SHORT_DELTA[dcode])
			if distance <= 0 do return false
		case dcode < 16 + ndirect:
			distance = dcode - 15
		case:
			d := dcode - ndirect - 16
			hcode := d >> npostfix
			lcode := d & postfix_mask
			nbits := uint(1 + (d >> (npostfix + 1)))
			offset := ((2 + hcode & 1) << nbits) - 4
			distance = ((offset + int(prefix.read(r, nbits))) << npostfix) + lcode + ndirect + 1
		}
		max_distance := min(b.window, b.pos)
		if distance > max_distance {
			// A word of the static dictionary.
			if copy_len < 4 || copy_len > 24 do return false
			nbits := uint(DICT_BITS[copy_len])
			word_id := distance - max_distance - 1
			index := word_id & (1 << nbits - 1)
			transform := word_id >> nbits
			if transform >= len(TRANSFORMS) do return false
			start := int(DICT_OFFSETS[copy_len]) + index * copy_len
			word: [64]u8
			n := transform_word(word[:], DICTIONARY[start:][:copy_len], &TRANSFORMS[transform])
			if n > end - b.pos do return false
			copy(out[b.pos:], word[:n])
			b.pos += n
			continue
		}
		if dcode != 0 do b.last = {distance, b.last[0], b.last[1], b.last[2]}
		if copy_len > end - b.pos do return false
		for _ in 0 ..< copy_len {
			out[b.pos] = out[b.pos - distance]
			b.pos += 1
		}
	}
	return true
}

// A dictionary word transformed (appendix B) into `dst`; its length.
@(private)
transform_word :: proc(dst: []u8, word: []u8, t: ^Word_Transform) -> int {
	n := copy(dst, t.prefix)
	w := word
	switch t.kind {
	case 1 ..= 9:   w = w[:max(len(w) - int(t.kind), 0)]
	case 12 ..= 20: w = w[min(int(t.kind) - 11, len(w)):]
	}
	copy(dst[n:], w)
	start := n
	n += len(w)
	ferment :: proc(w: []u8, pos: int) -> int {
		switch {
		case w[pos] < 192:
			if w[pos] >= 'a' && w[pos] <= 'z' do w[pos] ~= 32
			return 1
		case w[pos] < 224:
			if pos + 1 < len(w) do w[pos + 1] ~= 32
			return 2
		}
		if pos + 2 < len(w) do w[pos + 2] ~= 5
		return 3
	}
	switch t.kind {
	case 10: if n > start do ferment(dst[start:n], 0)
	case 11: for i := start; i < n; i += ferment(dst[start:n], i - start) {}
	}
	n += copy(dst[n:], t.suffix)
	return n
}

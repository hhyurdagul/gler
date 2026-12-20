// What the WebP lossless (VP8L) and Brotli decoders share: a reader of bits
// packed least significant first, and canonical prefix (Huffman) codes as
// both formats (and DEFLATE) assign them from code lengths, at most 15 bits.
// Reading past the data's end gives zeros and marks the reader, so a
// damaged stream is found out where it is checked, never by a panic.
package skald_prefix

import "base:runtime"

Bit_Reader :: struct {
	data:     []u8,
	pos:      int, // the next byte to load
	buf:      u64, // loaded bits, the next one at bit 0
	n:        uint, // how many
	past_end: bool, // a read went past the data's end (and got zeros)
}

reader :: proc(data: []u8) -> Bit_Reader {
	return {data = data}
}

@(private)
fill :: #force_inline proc(r: ^Bit_Reader) {
	for r.n <= 56 && r.pos < len(r.data) {
		r.buf |= u64(r.data[r.pos]) << r.n
		r.pos += 1
		r.n += 8
	}
}

// The next `n` (0 to 32) bits, without taking them.
peek :: #force_inline proc(r: ^Bit_Reader, n: uint) -> u32 {
	if r.n < n do fill(r)
	return u32(r.buf & (1 << n - 1))
}

// Takes `n` bits (as many as peek looked at, or fewer).
skip :: #force_inline proc(r: ^Bit_Reader, n: uint) {
	if r.n < n {
		fill(r)
		if r.n < n {
			r.past_end = true
			r.buf, r.n = 0, 0
			return
		}
	}
	r.buf >>= n
	r.n -= n
}

// Reads `n` (0 to 32) bits, the first one the lowest.
read :: #force_inline proc(r: ^Bit_Reader, n: uint) -> u32 {
	v := peek(r, n)
	skip(r, n)
	return v
}

// The bits up to the next byte boundary, dropped; the byte reached.
align :: proc(r: ^Bit_Reader) -> int {
	skip(r, r.n % 8)
	return r.pos - int(r.n / 8)
}

MAX_LENGTH :: 15

// FAST_BITS of the next bits find a code that short at once.
@(private)
FAST_BITS :: 8

// A canonical prefix code. A code of one symbol takes no bits.
Code :: struct {
	single:  i32, // that symbol, else -1
	fast:    [1 << FAST_BITS]u16, // the next FAST_BITS bits' symbol << 4 | its length, 0 for a longer code
	count:   [MAX_LENGTH + 1]u16, // codes of each length
	symbols: []u16, // the symbols by code
}

// Builds the code of `lengths` (0: a symbol without a code). False when
// they make no code: none, or a set that is over-full or (two codes or
// more) not complete. Its symbols are made with `allocator`.
build :: proc(c: ^Code, lengths: []u8, allocator: runtime.Allocator) -> bool {
	c.count = {}
	n := 0
	for l in lengths {
		if l > MAX_LENGTH do return false
		c.count[l] += 1
	}
	c.count[0] = 0
	for k in 1 ..= MAX_LENGTH do n += int(c.count[k])
	if n == 0 do return false
	if n == 1 {
		for l, s in lengths do if l != 0 do c.single = i32(s)
		return true
	}
	c.single = -1
	left := 1
	for k in 1 ..= MAX_LENGTH {
		left = left * 2 - int(c.count[k])
		if left < 0 do return false
	}
	if left != 0 do return false
	offs: [MAX_LENGTH + 2]int
	for k in 1 ..= MAX_LENGTH do offs[k + 1] = offs[k] + int(c.count[k])
	syms, err := make([]u16, n, allocator)
	if err != nil do return false
	c.symbols = syms
	for l, s in lengths do if l != 0 {
		c.symbols[offs[l]] = u16(s)
		offs[l] += 1
	}
	// The short codes in the fast table, at their bits reversed (the first
	// bit read is the code's highest).
	c.fast = {}
	code, k := 0, 0
	for l in 1 ..= FAST_BITS {
		for _ in 0 ..< c.count[l] {
			rev := 0
			for b in 0 ..< l do rev |= (code >> uint(b) & 1) << uint(l - 1 - b)
			for i := rev; i < len(c.fast); i += 1 << uint(l) do c.fast[i] = c.symbols[k] << 4 | u16(l)
			code += 1
			k += 1
		}
		code <<= 1
	}
	return true
}

// Reads a symbol of code `c`.
decode :: proc(r: ^Bit_Reader, c: ^Code) -> int {
	if c.single >= 0 do return int(c.single)
	bits := peek(r, MAX_LENGTH)
	if e := c.fast[bits & (1 << FAST_BITS - 1)]; e != 0 {
		skip(r, uint(e & 15))
		return int(e >> 4)
	}
	code, first, index := 0, 0, 0
	for l in 1 ..= MAX_LENGTH {
		code |= int(bits >> uint(l - 1) & 1)
		count := int(c.count[l])
		if code - first < count {
			skip(r, uint(l))
			return int(c.symbols[index + code - first])
		}
		index += count
		first = (first + count) << 1
		code <<= 1
	}
	return 0 // unreachable for a complete code
}

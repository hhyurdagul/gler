// What the WOFF and WOFF2 decoders share: reading big-endian values and
// writing the sfnt (TrueType or OpenType file) their tables make.
package skald_sfnt

import "base:runtime"

// The most bytes a decoded font may take (and any table in it).
MAX_SIZE :: 1 << 28

u16be :: #force_inline proc(b: []u8, at: int) -> u16 {return u16(b[at]) << 8 | u16(b[at + 1])}
u32be :: #force_inline proc(b: []u8, at: int) -> u32 {return u32(u16be(b, at)) << 16 | u32(u16be(b, at + 2))}

put16 :: #force_inline proc(b: []u8, at: int, v: u16) {
	b[at], b[at + 1] = u8(v >> 8), u8(v)
}

put32 :: #force_inline proc(b: []u8, at: int, v: u32) {
	put16(b, at, u16(v >> 16))
	put16(b, at + 2, u16(v))
}

// The OpenType checksum of `data` (zero-padded to 4 bytes).
checksum :: proc(data: []u8) -> u32 {
	sum: u32
	n := len(data) &~ 3
	for k := 0; k < n; k += 4 do sum += u32be(data, k)
	if n < len(data) {
		last: [4]u8
		copy(last[:], data[n:])
		sum += u32be(last[:], 0)
	}
	return sum
}

Table :: struct {
	tag:  string,
	data: []u8,
}

// The font of `tables` (`flavor` its sfnt version): its directory sorted by
// tag, the tables' data laid out in the order `tables` has them, each from
// a 4-byte boundary, zero-padded. With `adjust`, the head table's
// checkSumAdjustment is computed for the whole font; else the head table
// is written as it is. Made with `allocator`; false when too large.
assemble :: proc(flavor: u32, tables: []Table, adjust: bool, allocator: runtime.Allocator) -> ([]u8, bool) {
	n := len(tables)
	size := 12 + 16 * n
	for t in tables {
		size += (len(t.data) + 3) &~ 3
		if size > MAX_SIZE do return nil, false
	}
	out, err := make([]u8, size, allocator)
	if err != nil do return nil, false
	put_offset_table(out, flavor, n)
	// Each table's offset, in layout order.
	offsets := make([]int, n, context.temp_allocator)
	at := 12 + 16 * n
	head := -1
	for t, k in tables {
		offsets[k] = at
		copy(out[at:], t.data)
		if t.tag == "head" && len(t.data) >= 12 {
			head = at
			if adjust do put32(out, at + 8, 0)
		}
		at += (len(t.data) + 3) &~ 3
	}
	// The directory, by tag.
	order := make([]Keyed, n, context.temp_allocator)
	for &o, k in order do o = {u64(u32be(transmute([]u8)tables[k].tag, 0)) if len(tables[k].tag) == 4 else 0, k}
	sort_keyed(order)
	for o, i in order {
		k := o.index
		e := 12 + 16 * i
		t := tables[k]
		copy(out[e:][:4], t.tag)
		data := out[offsets[k]:][:len(t.data)]
		sum := checksum(data)
		if offsets[k] == head do sum = checksum(data[:8]) + checksum(data[12:]) // its adjustment left out
		put32(out, e + 4, sum)
		put32(out, e + 8, u32(offsets[k]))
		put32(out, e + 12, u32(len(t.data)))
	}
	if adjust && head >= 0 do put32(out, head + 8, 0xb1b0afba - checksum(out))
	return out, true
}

// A font's offset table at the start of `out`: its sfnt version, its `n`
// tables and the binary search fields made from them.
put_offset_table :: proc(out: []u8, flavor: u32, n: int) {
	selector := 0
	for 2 << uint(selector) <= n do selector += 1
	search := 16 << uint(selector)
	put32(out, 0, flavor)
	put16(out, 4, u16(n))
	put16(out, 6, u16(search))
	put16(out, 8, u16(selector))
	put16(out, 10, u16(n * 16 - search))
}

// An index with the key it sorts by.
Keyed :: struct {
	key:   u64,
	index: int,
}

// Sorts `items` by key (not stably): a shell sort, small, and no generic
// sort instantiated for it.
sort_keyed :: proc(items: []Keyed) {
	for gap := len(items) / 2; gap > 0; gap /= 2 {
		for i in gap ..< len(items) {
			for j := i; j >= gap && items[j].key < items[j - gap].key; j -= gap do items[j], items[j - gap] = items[j - gap], items[j]
		}
	}
}

// WOFF fonts (WOFF 1.0), opted into: importing this package registers the
// format, so add_font and @font-face load .woff files too, as the sfnt
// they hold: its tables inflated (zlib, core:compress) and laid out in the
// order the file stores them, which gives the original font back byte for
// byte. An app that does not import it carries no WOFF decoder, and its
// WOFF fonts do not load ("format not enabled: import gler/formats/woff").
//
//	import _ "gler/formats/woff"
package gler_woff

import "base:runtime"
import "core:compress/deflate"
import gler "../.."
import sfnt "../sfnt"

@(init, private)
register :: proc "contextless" () {
	gler.register_font_format({"woff", sniff, decode})
}

sniff :: proc(data: []u8) -> bool {
	return len(data) >= 4 && string(data[:4]) == "wOFF"
}

// The sfnt in WOFF file `data`, made with `allocator`. Returns an error
// message (static), "" when decoded.
decode :: proc(data: []u8, allocator: runtime.Allocator) -> ([]u8, string) {
	DAMAGED :: "damaged WOFF font"
	if len(data) < 44 || !sniff(data) do return nil, DAMAGED
	flavor := sfnt.u32be(data, 4)
	if flavor == 0x74746366 do return nil, "WOFF font collections are not supported" // 'ttcf': WOFF 1.0 has none
	n := int(sfnt.u16be(data, 12))
	if 44 + 20 * n > len(data) do return nil, DAMAGED
	tables := make([]sfnt.Table, n, context.temp_allocator)
	order := make([]sfnt.Keyed, n, context.temp_allocator)
	total := 0
	for &t, k in tables {
		d := 44 + 20 * k
		// (Compared before they are ints, which are 32 bits on the web.)
		offset32, comp32, orig32 := sfnt.u32be(data, d + 4), sfnt.u32be(data, d + 8), sfnt.u32be(data, d + 12)
		if comp32 > orig32 || orig32 > sfnt.MAX_SIZE || u64(offset32) + u64(comp32) > u64(len(data)) do return nil, DAMAGED
		offset, comp, orig := int(offset32), int(comp32), int(orig32)
		total += orig
		if total > sfnt.MAX_SIZE do return nil, "WOFF font too large"
		src := data[offset:][:comp]
		order[k] = {u64(offset), k}
		t = {string(data[d:][:4]), src}
		if comp == orig do continue
		buf := make([dynamic]u8, context.temp_allocator)
		if deflate.decompress_zlib(&buf, src, orig, allocator = context.temp_allocator) != nil || len(buf) != orig do return nil, DAMAGED
		t.data = buf[:]
	}
	// The tables in the order the file stores them: the original font's.
	sfnt.sort_keyed(order)
	laid := make([]sfnt.Table, n, context.temp_allocator)
	for o, k in order do laid[k] = tables[o.index]
	out, ok := sfnt.assemble(flavor, laid, false, allocator)
	if !ok do return nil, "WOFF font too large"
	return out, ""
}

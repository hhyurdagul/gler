// WOFF2 fonts, opted into: importing this package registers the format, so
// add_font and @font-face load .woff2 files too, as the sfnt they hold:
// its tables Brotli-decompressed (RFC 7932, written here, with the 120 KB
// static dictionary it needs) and its transformed glyf, loca and hmtx
// tables rebuilt. The rebuilt font is laid out as fontTools lays out the
// fonts it decompresses (tables in the order OpenType recommends, glyphs
// encoded as its compiler encodes them), so a font converted by fontTools
// comes back byte for byte. Font collections in WOFF2 are refused. An app
// that does not import it carries no WOFF2 decoder, and its WOFF2 fonts do
// not load ("format not enabled: import skald/formats/woff2").
//
//	import _ "skald/formats/woff2"
package skald_woff2

import "base:runtime"
import sk "../.."
import sfnt "../sfnt"

@(init, private)
register :: proc "contextless" () {
	sk.register_font_format({"woff2", sniff, decode})
}

sniff :: proc(data: []u8) -> bool {
	return len(data) >= 4 && string(data[:4]) == "wOF2"
}

@(private)
DAMAGED :: "damaged WOFF2 font"

// The tags of the directory's flags 0..62.
@(private)
KNOWN_TAGS := [63]string {
	"cmap", "head", "hhea", "hmtx", "maxp", "name", "OS/2", "post", "cvt ", "fpgm", "glyf", "loca", "prep", "CFF ", "VORG", "EBDT",
	"EBLC", "gasp", "hdmx", "kern", "LTSH", "PCLT", "VDMX", "vhea", "vmtx", "BASE", "GDEF", "GPOS", "GSUB", "EBSC", "JSTF", "MATH",
	"CBDT", "CBLC", "COLR", "CPAL", "SVG ", "sbix", "acnt", "avar", "bdat", "bloc", "bsln", "cvar", "fdsc", "feat", "fmtx", "fvar",
	"gvar", "hsty", "just", "lcar", "mort", "morx", "opbd", "prop", "trak", "Zapf", "Silf", "Glat", "Gloc", "Feat", "Sill",
}

// The table order fontTools writes (OpenType's recommendation): TrueType's
// or, with a CFF table, OpenType's; then the rest by tag, DSIG last.
@(private)
TRUETYPE_ORDER := [?]string{"head", "hhea", "maxp", "OS/2", "hmtx", "LTSH", "VDMX", "hdmx", "cmap", "fpgm", "prep", "cvt ", "loca", "glyf", "kern", "name", "post", "gasp", "PCLT"}
@(private)
CFF_ORDER := [?]string{"head", "hhea", "maxp", "OS/2", "name", "cmap", "post", "CFF "}

// Reads big-endian values and WOFF2's variable-length ones; past the end
// it gives zeros and remembers it.
@(private)
Reader :: struct {
	data: []u8,
	pos:  int,
	bad:  bool,
}

@(private)
take :: proc(r: ^Reader, n: int) -> []u8 {
	if n < 0 || n > len(r.data) - r.pos {
		r.bad = true
		r.pos = len(r.data)
		return nil
	}
	b := r.data[r.pos:][:n]
	r.pos += n
	return b
}

@(private)
read8 :: proc(r: ^Reader) -> u8 {
	b := take(r, 1)
	return b[0] if b != nil else 0
}

@(private)
read16 :: proc(r: ^Reader) -> u16 {
	b := take(r, 2)
	return sfnt.u16be(b, 0) if b != nil else 0
}

@(private)
read32 :: proc(r: ^Reader) -> u32 {
	b := take(r, 4)
	return sfnt.u32be(b, 0) if b != nil else 0
}

// UIntBase128: no leading zeros, at most 5 bytes, at most 32 bits.
@(private)
read_base128 :: proc(r: ^Reader) -> u32 {
	v: u32
	for i in 0 ..< 5 {
		b := read8(r)
		if (i == 0 && b == 0x80) || v & 0xfe000000 != 0 {
			r.bad = true
			return 0
		}
		v = v << 7 | u32(b & 0x7f)
		if b & 0x80 == 0 do return v
	}
	r.bad = true
	return 0
}

@(private)
read255 :: proc(r: ^Reader) -> int {
	switch c := read8(r); c {
	case 253: return int(read16(r))
	case 255: return 253 + int(read8(r))
	case 254: return 506 + int(read8(r))
	case:     return int(c)
	}
}

@(private)
Entry :: struct {
	tag:         string,
	version:     int,
	transformed: bool,
	orig:        int,
	size:        int, // in the decompressed block
	data:        []u8,
}

// The sfnt in WOFF2 file `data`, made with `allocator`. Returns an error
// message (static), "" when decoded.
decode :: proc(data: []u8, allocator: runtime.Allocator) -> ([]u8, string) {
	if len(data) < 48 || !sniff(data) do return nil, DAMAGED
	flavor := sfnt.u32be(data, 4)
	if flavor == 0x74746366 do return nil, "WOFF2 font collections are not supported" // 'ttcf'
	n := int(sfnt.u16be(data, 12))
	compressed := sfnt.u32be(data, 20)
	r := Reader{data = data, pos = 48}
	entries := make([]Entry, n, context.temp_allocator)
	total := 0
	for &e in entries {
		flags := read8(&r)
		e.tag = KNOWN_TAGS[flags & 63] if flags & 63 != 63 else string(take(&r, 4))
		e.version = int(flags >> 6)
		orig := read_base128(&r)
		if orig > sfnt.MAX_SIZE do return nil, "WOFF2 font too large"
		e.orig = int(orig)
		size := e.orig
		switch e.tag {
		case "glyf", "loca":
			if e.version == 1 || e.version == 2 do return nil, DAMAGED
			e.transformed = e.version == 0
		case "hmtx":
			if e.version > 1 do return nil, DAMAGED
			e.transformed = e.version == 1
		case:
			if e.version != 0 do return nil, DAMAGED
		}
		if e.transformed {
			t := read_base128(&r)
			if t > sfnt.MAX_SIZE do return nil, "WOFF2 font too large"
			size = int(t)
			if e.tag == "loca" && size != 0 do return nil, DAMAGED
		}
		total += size
		if total > sfnt.MAX_SIZE do return nil, "WOFF2 font too large"
		e.size = size
	}
	if r.bad || u64(compressed) > u64(len(data) - r.pos) do return nil, DAMAGED
	block, ok := brotli_decompress(data[r.pos:][:int(compressed)], total, context.temp_allocator)
	if !ok do return nil, DAMAGED
	at := 0
	glyf, loca, hmtx, hhea, maxp, head := -1, -1, -1, -1, -1, -1
	for &e, k in entries {
		e.data = block[at:][:e.size]
		at += e.size
		switch e.tag {
		case "glyf": glyf = k
		case "loca": loca = k
		case "hmtx": hmtx = k
		case "hhea": hhea = k
		case "maxp": maxp = k
		case "head": head = k
		}
	}
	// glyf and loca are transformed together or not at all.
	if (glyf >= 0 && entries[glyf].transformed) != (loca >= 0 && entries[loca].transformed) do return nil, DAMAGED
	xmins: []i16
	if glyf >= 0 && entries[glyf].transformed {
		g := &entries[glyf]
		glyf_data, loca_data, mins, err := reconstruct_glyf(g.data, entries[loca].orig)
		if err != "" do return nil, err
		g.data, entries[loca].data, xmins = glyf_data, loca_data, mins
	}
	if hmtx >= 0 && entries[hmtx].transformed {
		if glyf < 0 || hhea < 0 || len(entries[hhea].data) < 36 do return nil, DAMAGED
		if xmins == nil {
			if loca < 0 || maxp < 0 || head < 0 do return nil, DAMAGED
			mins, mok := glyph_xmins(entries[glyf].data, entries[loca].data, entries[maxp].data, entries[head].data)
			if !mok do return nil, DAMAGED
			xmins = mins
		}
		h, hok := reconstruct_hmtx(entries[hmtx].data, int(sfnt.u16be(entries[hhea].data, 34)), xmins)
		if !hok do return nil, DAMAGED
		entries[hmtx].data = h
	}
	// Laid out as fontTools lays out a font it writes.
	cff := false
	for e in entries do if e.tag == "CFF " do cff = true
	order := make([]sfnt.Keyed, n, context.temp_allocator)
	for e, k in entries {
		group := u64(len(TRUETYPE_ORDER)) + 1
		list := CFF_ORDER[:] if cff else TRUETYPE_ORDER[:]
		for t, i in list do if t == e.tag do group = u64(i)
		if e.tag == "DSIG" do group += 1
		key := u64(sfnt.u32be(transmute([]u8)e.tag, 0)) if len(e.tag) == 4 else 0
		order[k] = {group << 32 | key, k}
	}
	sfnt.sort_keyed(order)
	tables := make([]sfnt.Table, n, context.temp_allocator)
	for o, k in order do tables[k] = {entries[o.index].tag, entries[o.index].data}
	out, aok := sfnt.assemble(flavor, tables, true, allocator)
	if !aok do return nil, "WOFF2 font too large"
	return out, ""
}

// Glyph flags (TrueType's 'glyf').
@(private)
ON_CURVE, X_SHORT, Y_SHORT, REPEAT, X_SAME, Y_SAME, OVERLAP_SIMPLE :: 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40
// Composite component flags.
@(private)
ARG_WORDS, HAVE_SCALE, MORE_COMPONENTS, HAVE_XY_SCALE, HAVE_2X2, HAVE_INSTRUCTIONS :: 0x0001, 0x0008, 0x0020, 0x0040, 0x0080, 0x0100

// The glyf and loca tables of a transformed glyf table (section 5.1), and
// each glyph's xMin (0 for an empty one). `loca_size` is the loca entry's
// length, which the index format must agree with.
@(private)
reconstruct_glyf :: proc(t: []u8, loca_size: int) -> (glyf, loca: []u8, xmins: []i16, err: string) {
	r := Reader{data = t}
	_ = read16(&r) // reserved
	option_flags := read16(&r)
	ng := int(read16(&r))
	index_format := read16(&r)
	sizes: [7]u32
	for &s in sizes do s = read32(&r)
	if r.bad do return nil, nil, nil, DAMAGED
	streams: [7]Reader
	for s, k in sizes {
		if u64(s) > u64(len(t) - r.pos) do return nil, nil, nil, DAMAGED
		streams[k] = {data = take(&r, int(s))}
	}
	ncontours, npoints, flags, glyphs, composites, bboxes, instructions := &streams[0], &streams[1], &streams[2], &streams[3], &streams[4], &streams[5], &streams[6]
	overlaps: []u8
	if option_flags & 1 != 0 do overlaps = take(&r, (ng + 7) >> 3)
	if r.bad || r.pos != len(t) || len(ncontours.data) != 2 * ng do return nil, nil, nil, DAMAGED
	bbox_bits := take(bboxes, 4 * ((ng + 31) / 32))
	if bboxes.bad do return nil, nil, nil, DAMAGED
	if loca_size != (ng + 1) * (2 if index_format == 0 else 4) do return nil, nil, nil, DAMAGED

	// The glyphs, unpadded, one after the other.
	out := make([dynamic]u8, 0, 2 * len(t), context.temp_allocator)
	starts := make([]int, ng + 1, context.temp_allocator)
	xmins = make([]i16, ng, context.temp_allocator)
	points := make([dynamic][2]int, context.temp_allocator)
	for g in 0 ..< ng {
		starts[g] = len(out)
		nc := i16(read16(ncontours))
		has_bbox := bbox_bits[g >> 3] & (0x80 >> uint(g & 7)) != 0
		bbox: [4]int
		if has_bbox do for &v in bbox do v = int(i16(read16(bboxes)))
		switch {
		case nc == 0:
			if has_bbox do return nil, nil, nil, DAMAGED
			continue
		case nc > 0:
			// Its contours' ends, points and instructions.
			ends := make([]int, nc, context.temp_allocator)
			end := -1
			for &e in ends {
				end += read255(npoints)
				if end < 0 || end > 0xffff do return nil, nil, nil, DAMAGED
				e = end
			}
			np := end + 1
			pflags := take(flags, np)
			clear(&points)
			x, y := 0, 0
			for f in pflags {
				dx, dy, ok := triplet(glyphs, f & 0x7f)
				if !ok do return nil, nil, nil, DAMAGED
				x += dx
				y += dy
				append(&points, [2]int{x, y})
			}
			ilen := read255(glyphs)
			code := take(instructions, ilen)
			if flags.bad || glyphs.bad || npoints.bad || instructions.bad do return nil, nil, nil, DAMAGED
			if !has_bbox {
				if np > 0 do bbox = {max(int), max(int), min(int), min(int)}
				for p in points do bbox = {min(bbox[0], p.x), min(bbox[1], p.y), max(bbox[2], p.x), max(bbox[3], p.y)}
			}
			if !put_header(&out, int(nc), bbox) do return nil, nil, nil, DAMAGED
			for e in ends do put_u16(&out, e)
			put_u16(&out, ilen)
			append(&out, ..code)
			overlap := overlaps != nil && overlaps[g >> 3] & (0x80 >> uint(g & 7)) != 0
			if !put_points(&out, points[:], pflags, overlap) do return nil, nil, nil, DAMAGED
		case nc == -1:
			// Composite: its components as they are, then any instructions.
			if !has_bbox || !put_header(&out, -1, bbox) do return nil, nil, nil, DAMAGED
			instructed := false
			for {
				head := take(composites, 4)
				if head == nil do return nil, nil, nil, DAMAGED
				f := sfnt.u16be(head, 0)
				n := 4 if f & ARG_WORDS != 0 else 2
				switch {
				case f & HAVE_SCALE != 0:    n += 2
				case f & HAVE_XY_SCALE != 0: n += 4
				case f & HAVE_2X2 != 0:      n += 8
				}
				args := take(composites, n)
				if args == nil do return nil, nil, nil, DAMAGED
				append(&out, ..head)
				append(&out, ..args)
				instructed = instructed || f & HAVE_INSTRUCTIONS != 0
				if f & MORE_COMPONENTS == 0 do break
			}
			if instructed {
				ilen := read255(glyphs)
				code := take(instructions, ilen)
				if glyphs.bad || instructions.bad do return nil, nil, nil, DAMAGED
				put_u16(&out, ilen)
				append(&out, ..code)
			}
		case:
			return nil, nil, nil, DAMAGED
		}
		xmins[g] = i16(bbox[0])
	}
	starts[ng] = len(out)
	if ncontours.bad || bboxes.bad do return nil, nil, nil, DAMAGED

	// Odd glyphs padded to even lengths when all fit 128 KiB (as fontTools
	// pads them, for loca's short format); one zero byte if all are empty.
	odd := 0
	for g in 0 ..< ng do odd += (starts[g + 1] - starts[g]) & 1
	pad := len(out) < 0x20000 && odd > 0 && len(out) + odd < 0x20000
	size := len(out) + (odd if pad else 0)
	glyf = make([]u8, max(size, 1), context.temp_allocator)
	loca = make([]u8, loca_size, context.temp_allocator)
	at := 0
	for g in 0 ..= ng {
		if index_format == 0 {
			if at & 1 != 0 || at >= 0x20000 do return nil, nil, nil, DAMAGED
			sfnt.put16(loca, 2 * g, u16(at / 2))
		} else {
			sfnt.put32(loca, 4 * g, u32(at))
		}
		if g == ng do break
		glyph := out[starts[g]:starts[g + 1]]
		copy(glyf[at:], glyph)
		at += len(glyph)
		if pad do at += len(glyph) & 1
	}
	return glyf, loca, xmins, ""
}

// A point's coordinate deltas from its flag (0..127) and the glyph
// stream (section 5.2).
@(private)
triplet :: proc(r: ^Reader, flag: u8) -> (dx, dy: int, ok: bool) {
	signed :: proc(flag: u8, v: int) -> int {return v if flag & 1 != 0 else -v}
	f := int(flag)
	switch {
	case flag < 10:
		b := take(r, 1)
		if b == nil do return
		dy = signed(flag, (f & 14) << 7 + int(b[0]))
	case flag < 20:
		b := take(r, 1)
		if b == nil do return
		dx = signed(flag, ((f - 10) & 14) << 7 + int(b[0]))
	case flag < 84:
		b := take(r, 1)
		if b == nil do return
		b0 := f - 20
		dx = signed(flag, 1 + (b0 & 0x30) + int(b[0] >> 4))
		dy = signed(flag >> 1, 1 + (b0 & 0x0c) << 2 + int(b[0] & 0x0f))
	case flag < 120:
		b := take(r, 2)
		if b == nil do return
		b0 := f - 84
		dx = signed(flag, 1 + (b0 / 12) << 8 + int(b[0]))
		dy = signed(flag >> 1, 1 + ((b0 % 12) >> 2) << 8 + int(b[1]))
	case flag < 124:
		b := take(r, 3)
		if b == nil do return
		dx = signed(flag, int(b[0]) << 4 + int(b[1] >> 4))
		dy = signed(flag >> 1, int(b[1] & 0x0f) << 8 + int(b[2]))
	case:
		b := take(r, 4)
		if b == nil do return
		dx = signed(flag, int(b[0]) << 8 + int(b[1]))
		dy = signed(flag >> 1, int(b[2]) << 8 + int(b[3]))
	}
	return dx, dy, true
}

@(private)
put_u16 :: proc(out: ^[dynamic]u8, v: int) {
	append(out, u8(v >> 8), u8(v))
}

// A glyph's header: its contour count and bounding box, each 16 bits.
@(private)
put_header :: proc(out: ^[dynamic]u8, nc: int, bbox: [4]int) -> bool {
	for v in bbox do if v < -32768 || v > 32767 do return false
	put_u16(out, nc)
	for v in bbox do put_u16(out, v)
	return true
}

// A simple glyph's flags and coordinates, as fontTools' compiler packs
// them: each delta in its shortest form, and a flag repeated three times
// or more written once with a count.
@(private)
put_points :: proc(out: ^[dynamic]u8, points: [][2]int, pflags: []u8, overlap: bool) -> bool {
	fs := make([dynamic]u8, 0, len(points), context.temp_allocator)
	xs := make([dynamic]u8, 0, len(points), context.temp_allocator)
	ys := make([dynamic]u8, 0, len(points), context.temp_allocator)
	last := -1
	repeat := 0
	prev: [2]int
	for p, i in points {
		d := p - prev
		prev = p
		flag := 0 if pflags[i] & 0x80 != 0 else ON_CURVE
		if i == 0 && overlap do flag |= OVERLAP_SIMPLE
		for v, axis in d {
			coords := &xs if axis == 0 else &ys
			short := X_SHORT if axis == 0 else Y_SHORT
			same := X_SAME if axis == 0 else Y_SAME
			switch {
			case v == 0:
				flag |= same
			case v >= -255 && v <= 255:
				flag |= short | (same if v > 0 else 0)
				append(coords, u8(abs(v)))
			case v >= -32768 && v <= 32767:
				put_u16(coords, v)
			case:
				return false
			}
		}
		if flag == last && repeat != 255 {
			repeat += 1
			if repeat == 1 {
				append(&fs, u8(flag))
			} else {
				fs[len(fs) - 2] = u8(flag | REPEAT)
				fs[len(fs) - 1] = u8(repeat)
			}
		} else {
			repeat = 0
			append(&fs, u8(flag))
		}
		last = flag
	}
	append(out, ..fs[:])
	append(out, ..xs[:])
	append(out, ..ys[:])
	return true
}

// A transformed hmtx table (section 5.4) with `nhm` long metrics and each
// glyph's xMin.
@(private)
reconstruct_hmtx :: proc(t: []u8, long_metrics: int, xmins: []i16) -> ([]u8, bool) {
	r := Reader{data = t}
	flags := read8(&r)
	if flags & 0xfc != 0 || flags & 3 == 0 do return nil, false
	ng := len(xmins)
	nhm := min(long_metrics, ng)
	if nhm == 0 && ng > 0 do return nil, false
	advances := take(&r, 2 * nhm)
	lsbs := take(&r, 2 * nhm) if flags & 1 == 0 else nil
	side := take(&r, 2 * (ng - nhm)) if flags & 2 == 0 else nil
	if r.bad || r.pos != len(t) do return nil, false
	out := make([]u8, 4 * nhm + 2 * (ng - nhm), context.temp_allocator)
	for g in 0 ..< ng {
		lsb := u16(xmins[g])
		if g < nhm {
			sfnt.put16(out, 4 * g, sfnt.u16be(advances, 2 * g))
			if lsbs != nil do lsb = sfnt.u16be(lsbs, 2 * g)
			sfnt.put16(out, 4 * g + 2, lsb)
		} else {
			if side != nil do lsb = sfnt.u16be(side, 2 * (g - nhm))
			sfnt.put16(out, 4 * nhm + 2 * (g - nhm), lsb)
		}
	}
	return out, true
}

// Each glyph's xMin from untransformed glyf and loca tables (0 for an
// empty glyph).
@(private)
glyph_xmins :: proc(glyf, loca, maxp, head: []u8) -> ([]i16, bool) {
	if len(maxp) < 6 || len(head) < 54 do return nil, false
	ng := int(sfnt.u16be(maxp, 4))
	short := sfnt.u16be(head, 50) == 0
	if len(loca) < (ng + 1) * (2 if short else 4) do return nil, false
	offset :: proc(loca: []u8, short: bool, g: int) -> int {
		return 2 * int(sfnt.u16be(loca, 2 * g)) if short else int(sfnt.u32be(loca, 4 * g))
	}
	xmins := make([]i16, ng, context.temp_allocator)
	for g in 0 ..< ng {
		a, b := offset(loca, short, g), offset(loca, short, g + 1)
		if a < 0 || b <= a do continue
		if b > len(glyf) || b - a < 10 do return nil, false
		xmins[g] = i16(sfnt.u16be(glyf, a + 2))
	}
	return xmins, true
}

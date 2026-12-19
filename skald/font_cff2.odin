package skald

import "core:math"
import stbtt "vendor:stb/truetype"

// Outlines from an OpenType 'CFF2' table (variable CFF, which stb_truetype
// cannot read), at an instance given by normalized axis coordinates.

@(private)
CFF2_MAX_STACK :: 513
@(private)
CFF2_MAX_DEPTH :: 10 // subroutine nesting
@(private)
CFF2_MAX_OPS :: 65536 // per glyph, against looping or exploding subroutines
@(private)
CFF2_MAX_VERTS :: 65536 // per glyph: one hlineto draws up to 513, so ops alone do not bound the outline
@(private)
CFF2_TRANSIENT :: 32 // Type 2's transient array (put, get)

@(private)
Cff2_Index :: struct {
	count:    int,
	off_size: int,
	offsets:  []byte,
	data:     []byte, // object data; INDEX offsets are 1-based into it
	size:     int, // bytes the INDEX takes in the table
}

// A 'CFF2' table, or a 'CFF ' one (font_cff1.odin): CFF's Type 2 charstrings
// are the same, in a table with 16-bit INDEX counts and without blends.
@(private)
Cff2 :: struct {
	data:        []byte, // the whole table
	count_size:  int, // bytes of an INDEX's count: 4 (CFF2), 2 (CFF)
	top:         []byte, // CFF: the Top DICT, whose Private DICT serves a font without FDArray
	charstrings: Cff2_Index,
	gsubrs:      Cff2_Index,
	fd_array:    Cff2_Index, // Font DICTs; empty: no local subroutines (CFF: the Top DICT's Private)
	fd_select:   []byte, // from the format byte to the table end; nil: every glyph uses FD 0
	vstore:      []byte, // ItemVariationStore, for the region counts blends need
	charset:     []byte, // CFF: from the format byte to the table end; nil: ISOAdobe (glyph = SID)
	seac:        bool, // CFF: seac accents can be found (not CID-keyed; an ISOAdobe charset or its own)
}

@(private)
Cff2_Exit :: enum u8 {
	End, // ran off the end of the charstring, or `return`
	Endchar,
	Fail,
}

@(private)
Cff2_Run :: struct {
	cff:         ^Cff2,
	local:       Cff2_Index,
	stack:       [CFF2_MAX_STACK]f32,
	sp:          int,
	stems:       int, // hint count so far, for the hintmask length
	vsindex:     int,
	ops:         int,
	x, y:        f32, // current point
	sx, sy:      f32, // start of the open contour
	open:        bool,
	coords:      []f32, // normalized; empty: the default instance
	scalars:     [CFF2_MAX_STACK]f32, // region scalars for vsindex `scalars_for - 1`
	scalars_for: int, // 0: none computed yet
	transient:   [CFF2_TRANSIENT]f32, // put and get
	seed:        u32, // random's generator: the same numbers every run, so a glyph always draws alike
	verts:       [dynamic]stbtt.vertex,
}

// Big-endian unsigned of `size` (1-4) bytes at `pos`. Values from 2^31 up are
// rejected so offsets stay positive on 32-bit targets.
@(private)
cff2_read :: proc(b: []byte, pos, size: int) -> (v: int, ok: bool) {
	if pos < 0 || size < 1 || size > 4 || pos > len(b) - size {
		return
	}
	if size == 4 && b[pos] >= 0x80 {
		return
	}
	for k in 0 ..< size {
		v = v << 8 | int(b[pos + k])
	}
	return v, true
}

@(private)
cff2_slice :: proc(b: []byte, start, size: int) -> ([]byte, bool) {
	if start < 0 || size < 0 || start > len(b) || size > len(b) - start {
		return nil, false
	}
	return b[start:][:size], true
}

// INDEX: count (`count_size` bytes: CFF2 4, CFF 2), then (if non-zero)
// offSize and count+1 offsets.
@(private)
cff2_index :: proc(b: []byte, pos: int, count_size := 4) -> (idx: Cff2_Index, ok: bool) {
	count := cff2_read(b, pos, count_size) or_return
	if count == 0 {
		return Cff2_Index{size = count_size}, true
	}
	size := cff2_read(b, pos + count_size, 1) or_return
	if size < 1 || size > 4 || count >= len(b) / size {
		return
	}
	head := pos + count_size + 1
	idx.offsets = cff2_slice(b, head, (count + 1) * size) or_return
	last := cff2_read(idx.offsets, count * size, size) or_return
	if last < 1 {
		return
	}
	idx.data = cff2_slice(b, head + len(idx.offsets), last - 1) or_return
	idx.count = count
	idx.off_size = size
	idx.size = count_size + 1 + len(idx.offsets) + len(idx.data)
	return idx, true
}

@(private)
cff2_index_get :: proc(idx: Cff2_Index, i: int) -> (obj: []byte, ok: bool) {
	if i < 0 || i >= idx.count {
		return
	}
	start := cff2_read(idx.offsets, i * idx.off_size, idx.off_size) or_return
	end := cff2_read(idx.offsets, (i + 1) * idx.off_size, idx.off_size) or_return
	if start < 1 || end < start || end - 1 > len(idx.data) {
		return
	}
	return idx.data[start - 1:end - 1], true
}

// Region count of ItemVariationData `vsindex`: the deltas per blended value.
@(private)
cff2_regions :: proc(c: ^Cff2, vsindex: int) -> (n: int, ok: bool) {
	count := cff2_read(c.vstore, 6, 2) or_return
	if vsindex < 0 || vsindex >= count {
		return
	}
	data := cff2_read(c.vstore, 8 + 4 * vsindex, 4) or_return
	return cff2_read(c.vstore, data + 4, 2)
}

@(private)
cff2_f2dot14 :: proc(b: []byte, pos: int) -> (v: f32, ok: bool) {
	u := cff2_read(b, pos, 2) or_return
	return f32(i16(u16(u))) / 16384, true
}

// Scalars at `coords` of the regions ItemVariationData `vsindex` lists, one
// per slot of `out` (the caller sizes it to the region count).
@(private)
cff2_scalars :: proc(c: ^Cff2, vsindex: int, coords: []f32, out: []f32) -> (ok: bool) {
	vs := c.vstore
	count := cff2_read(vs, 6, 2) or_return
	if vsindex < 0 || vsindex >= count {
		return
	}
	data := cff2_read(vs, 8 + 4 * vsindex, 4) or_return
	list := cff2_read(vs, 2, 4) or_return
	axes := cff2_read(vs, list, 2) or_return
	regions := cff2_read(vs, list + 2, 2) or_return
	if axes > 0 && regions > len(vs) / (axes * 6) {
		return
	}
	for &scalar, r in out {
		region := cff2_read(vs, data + 6 + 2 * r, 2) or_return
		if region >= regions {
			return
		}
		scalar = 1
		for a in 0 ..< axes {
			at := list + 4 + (region * axes + a) * 6
			start := cff2_f2dot14(vs, at) or_return
			peak := cff2_f2dot14(vs, at + 2) or_return
			end := cff2_f2dot14(vs, at + 4) or_return
			// Malformed or axis-spanning ranges, and zero peaks, don't constrain.
			if start > peak || peak > end || peak == 0 || (start < 0 && end > 0) {
				continue
			}
			v := coords[a] if a < len(coords) else 0
			if v == peak {
				continue
			}
			if v <= start || v >= end {
				scalar = 0
				break
			}
			scalar *= (v - start) / (peak - start) if v < peak else (end - v) / (end - peak)
		}
	}
	return true
}

// Table `tag` of the font whose table directory is at `fontstart`.
@(private)
cff2_table :: proc(font: []byte, fontstart: int, tag: string) -> (table: []byte, ok: bool) {
	count := cff2_read(font, fontstart + 4, 2) or_return
	for i in 0 ..< count {
		rec := cff2_slice(font, fontstart + 12 + 16 * i, 16) or_return
		if string(rec[:4]) == tag {
			at := cff2_read(rec, 8, 4) or_return
			size := cff2_read(rec, 12, 4) or_return
			return cff2_slice(font, at, size)
		}
	}
	return
}

// 'fvar' axis records, each `size` (at least 20) bytes.
@(private)
cff2_fvar_axes :: proc(font: []byte, fontstart: int) -> (axes: []byte, count, size: int, ok: bool) {
	fvar := cff2_table(font, fontstart, "fvar") or_return
	at := cff2_read(fvar, 4, 2) or_return
	count = cff2_read(fvar, 8, 2) or_return
	size = cff2_read(fvar, 10, 2) or_return
	if size < 20 {
		return
	}
	axes = cff2_slice(fvar, at, count * size) or_return
	return axes, count, size, true
}

// 16.16 at `pos`; the caller has bounds-checked it.
@(private)
cff2_fixed :: proc(b: []byte, pos: int) -> f32 {
	u := u32(b[pos]) << 24 | u32(b[pos + 1]) << 16 | u32(b[pos + 2]) << 8 | u32(b[pos + 3])
	return f32(i32(u)) / 65536
}

// Coordinates are F2DOT14 values.
@(private)
cff2_round14 :: proc(v: f32) -> f32 {
	return clamp(math.round(v * 16384) / 16384, -1, 1)
}

// Maps `v` through the 'avar' segment map at `pos`, piecewise linearly.
@(private)
cff2_avar_map :: proc(avar: []byte, pos: int, v: f32) -> (mapped: f32, next: int, ok: bool) {
	count := cff2_read(avar, pos, 2) or_return
	maps := cff2_slice(avar, pos + 2, count * 4) or_return
	next = pos + 2 + len(maps)
	if count == 0 {
		return v, next, true
	}
	from0 := cff2_f2dot14(maps, 0) or_return
	to0 := cff2_f2dot14(maps, 2) or_return
	if v <= from0 {
		return v + to0 - from0, next, true
	}
	for k in 1 ..< count {
		from1 := cff2_f2dot14(maps, 4 * k) or_return
		to1 := cff2_f2dot14(maps, 4 * k + 2) or_return
		if v < from1 {
			return to0 + (to1 - to0) * (v - from0) / (from1 - from0), next, true
		}
		from0, to0 = from1, to1
	}
	return v + to0 - from0, next, true
}

// The range of 'fvar' axis `tag` (its minimum and maximum); false when the
// font has no such axis.
@(private)
fvar_axis :: proc(font: []byte, fontstart: int, tag: string) -> (lo, hi: f32, ok: bool) {
	axes, count, size := cff2_fvar_axes(font, fontstart) or_return
	for a in 0 ..< count {
		rec := axes[a * size:]
		if string(rec[:4]) != tag do continue
		lo, hi = cff2_fixed(rec, 4), cff2_fixed(rec, 12)
		return min(lo, hi), max(lo, hi), true
	}
	return
}

// Normalized coordinates of the instance with 'wght' at `wght`, 'wdth' at
// `wdth` (percent) and, when given, 'slnt' at the oblique angle `slnt`
// (degrees clockwise: the axis value negated), each clamped to its axis
// range, every other axis at its default; nil without 'fvar'. Any variable
// font's (gvar or CFF2).
@(private)
variation_coords :: proc(font: []byte, fontstart: int, wght: f32, wdth: f32 = 100, slnt: Maybe(f32) = nil, allocator := context.allocator) -> []f32 {
	axes, count, size, ok := cff2_fvar_axes(font, fontstart)
	if !ok || count == 0 {
		return nil
	}
	avar, has_avar := cff2_table(font, fontstart, "avar")
	if has_avar {
		n, _ := cff2_read(avar, 6, 2)
		has_avar = n == count
	}
	at := 8 // next avar segment map
	coords := make([]f32, count, allocator)
	for &coord, a in coords {
		rec := axes[a * size:]
		v: f32
		want, moves := wght, true
		switch string(rec[:4]) {
		case "wght":
		case "wdth": want = wdth
		case "slnt":
			angle, has := slnt.?
			want, moves = -angle, has
		case:        moves = false
		}
		if moves {
			lo, def, hi := cff2_fixed(rec, 4), cff2_fixed(rec, 8), cff2_fixed(rec, 12)
			w := clamp(want, min(lo, hi), max(lo, hi))
			if w < def && def > lo {
				v = (w - def) / (def - lo)
			} else if w > def && hi > def {
				v = (w - def) / (hi - def)
			}
		}
		v = cff2_round14(v)
		if has_avar {
			// A malformed map leaves this and later axes unmapped.
			mapped, next, mapped_ok := cff2_avar_map(avar, at, v)
			if mapped_ok {
				v, at = cff2_round14(mapped), next
			}
			has_avar = mapped_ok
		}
		coord = v
	}
	return coords
}

// Operands of operator `op` (escaped ones as 1200 + second byte) in a DICT,
// copied into `out`. Reals read as 0: none of the entries used here are real.
@(private)
cff2_dict_get :: proc(c: ^Cff2, dict: []byte, op: int, out: []int) -> (n: int, found: bool) {
	stack: [CFF2_MAX_STACK]int
	sp, vsindex, i := 0, 0, 0
	for i < len(dict) {
		b0 := int(dict[i])
		v: int
		switch b0 {
		case 0 ..= 27:
			key := b0
			i += 1
			if b0 == 12 {
				if i >= len(dict) {
					return
				}
				key = 1200 + int(dict[i])
				i += 1
			}
			if key == 23 {
				// blend: n defaults, n*k deltas, n; keep the defaults
				if sp < 1 {
					return
				}
				count := stack[sp - 1]
				k, ok := cff2_regions(c, vsindex)
				if !ok || count < 0 || count > (sp - 1) / (k + 1) {
					return
				}
				sp = sp - 1 - count * k
				continue
			}
			if key == 22 && sp > 0 {
				vsindex = stack[sp - 1]
			}
			if key == op {
				return copy(out, stack[:sp]), true
			}
			sp = 0
			continue
		case 28:
			if i + 3 > len(dict) {
				return
			}
			v = int(i16(u16(dict[i + 1]) << 8 | u16(dict[i + 2])))
			i += 3
		case 29:
			if i + 5 > len(dict) {
				return
			}
			v = int(i32(u32(dict[i + 1]) << 24 | u32(dict[i + 2]) << 16 | u32(dict[i + 3]) << 8 | u32(dict[i + 4])))
			i += 5
		case 30:
			// Nibbles up to the 0xf terminator.
			i += 1
			for {
				if i >= len(dict) {
					return
				}
				nib := dict[i]
				i += 1
				if nib & 0x0f == 0x0f || nib >> 4 == 0x0f {
					break
				}
			}
		case 32 ..= 246:
			v = b0 - 139
			i += 1
		case 247 ..= 250:
			if i + 2 > len(dict) {
				return
			}
			v = (b0 - 247) * 256 + int(dict[i + 1]) + 108
			i += 2
		case 251 ..= 254:
			if i + 2 > len(dict) {
				return
			}
			v = -(b0 - 251) * 256 - int(dict[i + 1]) - 108
			i += 2
		case:
			return
		}
		if sp >= len(stack) {
			return
		}
		stack[sp] = v
		sp += 1
	}
	return
}

@(private)
cff2_init :: proc(table: []byte) -> (c: Cff2, ok: bool) {
	major := cff2_read(table, 0, 1) or_return
	header := cff2_read(table, 2, 1) or_return
	top_len := cff2_read(table, 3, 2) or_return
	if major != 2 {
		return
	}
	top := cff2_slice(table, header, top_len) or_return
	c.data, c.count_size = table, 4
	c.gsubrs = cff2_index(table, header + top_len) or_return

	v: [1]int
	if n, found := cff2_dict_get(&c, top, 24, v[:]); found && n == 1 {
		// The store is prefixed by its u16 length.
		size := cff2_read(table, v[0], 2) or_return
		c.vstore = cff2_slice(table, v[0] + 2, size) or_return
	}
	if n, found := cff2_dict_get(&c, top, 17, v[:]); !found || n != 1 {
		return
	}
	c.charstrings = cff2_index(table, v[0]) or_return
	if c.charstrings.count == 0 {
		return
	}
	if n, found := cff2_dict_get(&c, top, 1236, v[:]); found && n == 1 {
		c.fd_array = cff2_index(table, v[0]) or_return
	}
	if n, found := cff2_dict_get(&c, top, 1237, v[:]); found && n == 1 && c.fd_array.count > 0 {
		c.fd_select = cff2_slice(table, v[0], len(table) - v[0]) or_return
	}
	return c, true
}

// Font DICT index of `glyph`, from FDSelect format 0, 3 or 4.
@(private)
cff2_fd :: proc(c: ^Cff2, glyph: int) -> (fd: int, ok: bool) {
	s := c.fd_select
	if s == nil {
		return 0, true
	}
	format := cff2_read(s, 0, 1) or_return
	if format == 0 {
		return cff2_read(s, 1 + glyph, 1)
	}
	// Ranges of (first glyph, fd) sorted by first, then a sentinel glyph.
	count, first, fd_size, base: int
	switch format {
	case 3:
		count = cff2_read(s, 1, 2) or_return
		first, fd_size, base = 2, 1, 3
	case 4:
		count = cff2_read(s, 1, 4) or_return
		first, fd_size, base = 4, 2, 5
	case:
		return
	}
	stride := first + fd_size
	if count < 1 || count > len(s) / stride {
		return
	}
	lo, hi := 0, count
	for hi - lo > 1 {
		mid := (lo + hi) / 2
		g := cff2_read(s, base + mid * stride, first) or_return
		if g <= glyph {
			lo = mid
		} else {
			hi = mid
		}
	}
	start := cff2_read(s, base + lo * stride, first) or_return
	end := cff2_read(s, base + (lo + 1) * stride, first) or_return
	if glyph < start || glyph >= end {
		return
	}
	return cff2_read(s, base + lo * stride + first, fd_size)
}

// Local subroutines and default vsindex from the glyph's Private DICT.
@(private)
cff2_private :: proc(c: ^Cff2, glyph: int) -> (local: Cff2_Index, vsindex: int, ok: bool) {
	font_dict := c.top
	if c.fd_array.count > 0 {
		fd := cff2_fd(c, glyph) or_return
		font_dict = cff2_index_get(c.fd_array, fd) or_return
	} else if font_dict == nil {
		return {}, 0, true
	}
	v: [2]int
	n, found := cff2_dict_get(c, font_dict, 18, v[:])
	if !found || n != 2 {
		return {}, 0, true
	}
	priv_at := v[1]
	priv := cff2_slice(c.data, priv_at, v[0]) or_return
	n, found = cff2_dict_get(c, priv, 22, v[:])
	if found && n == 1 {
		vsindex = v[0]
	}
	n, found = cff2_dict_get(c, priv, 19, v[:])
	if found && n == 1 {
		// Subrs is relative to the Private DICT.
		if v[0] < 0 || v[0] > len(c.data) - priv_at {
			return
		}
		local = cff2_index(c.data, priv_at + v[0], c.count_size) or_return
	}
	return local, vsindex, true
}

@(private)
cff2_glyph_shape :: proc(c: ^Cff2, glyph: int, coords: []f32, allocator := context.allocator) -> []stbtt.vertex {
	cs, ok := cff2_index_get(c.charstrings, glyph)
	if !ok || len(cs) == 0 {
		return nil
	}
	r := Cff2_Run {
		cff    = c,
		coords = coords,
	}
	r.local, r.vsindex, ok = cff2_private(c, glyph)
	if !ok {
		return nil
	}
	r.verts = make([dynamic]stbtt.vertex, 0, 64, allocator)
	if cff2_run(&r, cs, 0) == .Fail {
		delete(r.verts)
		return nil
	}
	cff2_close(&r)
	if len(r.verts) == 0 {
		delete(r.verts)
		return nil
	}
	return r.verts[:]
}

@(private)
cff2_bias :: proc(count: int) -> int {
	if count < 1240 {
		return 107
	}
	if count < 33900 {
		return 1131
	}
	return 32768
}

// Operand as an integer; clamped first, since converting an out-of-range
// float is undefined.
@(private)
cff2_int :: proc(v: f32) -> int {
	return int(clamp(v, -(1 << 24), 1 << 24))
}

@(private)
cff2_coord :: proc(v: f32) -> stbtt.vertex_type {
	return stbtt.vertex_type(clamp(math.round(v), -32768, 32767))
}

@(private)
cff2_emit :: proc(r: ^Cff2_Run, type: stbtt.vmove, x, y: f32, cx: f32 = 0, cy: f32 = 0, cx1: f32 = 0, cy1: f32 = 0) {
	append(&r.verts, stbtt.vertex {
		x = cff2_coord(x),
		y = cff2_coord(y),
		cx = cff2_coord(cx),
		cy = cff2_coord(cy),
		cx1 = cff2_coord(cx1),
		cy1 = cff2_coord(cy1),
		type = u8(type),
	})
}

// Closes the open contour with a line back to its start. The current point
// stays put: the next moveto is relative to the last drawn point.
@(private)
cff2_close :: proc(r: ^Cff2_Run) {
	if !r.open {
		return
	}
	r.open = false
	if r.verts[len(r.verts) - 1].type == u8(stbtt.vmove.vmove) {
		pop(&r.verts) // nothing drawn
		return
	}
	if r.x != r.sx || r.y != r.sy {
		cff2_emit(r, .vline, r.sx, r.sy)
	}
}

@(private)
cff2_move :: proc(r: ^Cff2_Run, dx, dy: f32) {
	cff2_close(r)
	r.x += dx
	r.y += dy
	r.sx, r.sy = r.x, r.y
	r.open = true
	cff2_emit(r, .vmove, r.x, r.y)
}

// Drawing without a moveto is malformed; start a contour at the current point.
@(private)
cff2_ensure_open :: proc(r: ^Cff2_Run) {
	if !r.open {
		cff2_move(r, 0, 0)
	}
}

@(private)
cff2_line :: proc(r: ^Cff2_Run, dx, dy: f32) {
	cff2_ensure_open(r)
	r.x += dx
	r.y += dy
	cff2_emit(r, .vline, r.x, r.y)
}

@(private)
cff2_curve :: proc(r: ^Cff2_Run, dx1, dy1, dx2, dy2, dx3, dy3: f32) {
	cff2_ensure_open(r)
	x1, y1 := r.x + dx1, r.y + dy1
	x2, y2 := x1 + dx2, y1 + dy2
	r.x, r.y = x2 + dx3, y2 + dy3
	cff2_emit(r, .vcubic, r.x, r.y, x1, y1, x2, y2)
}

// Interprets a charstring: Type 2 (its width operand left on the stack,
// unread) plus CFF2's blend and vsindex.
@(private)
cff2_run :: proc(r: ^Cff2_Run, cs: []byte, depth: int) -> Cff2_Exit {
	if depth > CFF2_MAX_DEPTH {
		return .Fail
	}
	s := &r.stack
	i := 0
	for i < len(cs) {
		b0 := int(cs[i])
		if b0 >= 32 || b0 == 28 {
			v: f32
			switch b0 {
			case 28:
				if i + 3 > len(cs) {
					return .Fail
				}
				v = f32(i16(u16(cs[i + 1]) << 8 | u16(cs[i + 2])))
				i += 3
			case 32 ..= 246:
				v = f32(b0 - 139)
				i += 1
			case 247 ..= 250:
				if i + 2 > len(cs) {
					return .Fail
				}
				v = f32((b0 - 247) * 256 + int(cs[i + 1]) + 108)
				i += 2
			case 251 ..= 254:
				if i + 2 > len(cs) {
					return .Fail
				}
				v = f32(-(b0 - 251) * 256 - int(cs[i + 1]) - 108)
				i += 2
			case:
				// 16.16 fixed
				if i + 5 > len(cs) {
					return .Fail
				}
				v = f32(i32(u32(cs[i + 1]) << 24 | u32(cs[i + 2]) << 16 | u32(cs[i + 3]) << 8 | u32(cs[i + 4]))) / 65536
				i += 5
			}
			if r.sp >= CFF2_MAX_STACK {
				return .Fail
			}
			s[r.sp] = v
			r.sp += 1
			continue
		}

		r.ops += 1
		if r.ops > CFF2_MAX_OPS || len(r.verts) > CFF2_MAX_VERTS {
			return .Fail
		}
		op := b0
		i += 1
		if op == 12 {
			if i >= len(cs) {
				return .Fail
			}
			op = 1200 + int(cs[i])
			i += 1
		}
		n := r.sp
		switch op {
		case 1, 3, 18, 23:
			// hstem, vstem, hstemhm, vstemhm
			r.stems += n / 2
		case 19, 20:
			// hintmask, cntrmask; leftover operands are an implicit vstem
			r.stems += n / 2
			i += (r.stems + 7) / 8
			if i > len(cs) {
				return .Fail
			}
		case 21:
			// rmoveto
			if n < 2 {
				return .Fail
			}
			cff2_move(r, s[n - 2], s[n - 1])
		case 22:
			// hmoveto
			if n < 1 {
				return .Fail
			}
			cff2_move(r, s[n - 1], 0)
		case 4:
			// vmoveto
			if n < 1 {
				return .Fail
			}
			cff2_move(r, 0, s[n - 1])
		case 5:
			// rlineto
			if n < 2 {
				return .Fail
			}
			for k := 0; k + 1 < n; k += 2 {
				cff2_line(r, s[k], s[k + 1])
			}
		case 6, 7:
			// hlineto, vlineto: alternating directions
			if n < 1 {
				return .Fail
			}
			horizontal := op == 6
			for k in 0 ..< n {
				if horizontal {
					cff2_line(r, s[k], 0)
				} else {
					cff2_line(r, 0, s[k])
				}
				horizontal = !horizontal
			}
		case 8:
			// rrcurveto
			if n < 6 {
				return .Fail
			}
			for k := 0; k + 5 < n; k += 6 {
				cff2_curve(r, s[k], s[k + 1], s[k + 2], s[k + 3], s[k + 4], s[k + 5])
			}
		case 24:
			// rcurveline: curves, then a line
			if n < 8 {
				return .Fail
			}
			k := 0
			for ; k + 6 <= n - 2; k += 6 {
				cff2_curve(r, s[k], s[k + 1], s[k + 2], s[k + 3], s[k + 4], s[k + 5])
			}
			cff2_line(r, s[n - 2], s[n - 1])
		case 25:
			// rlinecurve: lines, then a curve
			if n < 8 {
				return .Fail
			}
			k := 0
			for ; k + 2 <= n - 6; k += 2 {
				cff2_line(r, s[k], s[k + 1])
			}
			cff2_curve(r, s[n - 6], s[n - 5], s[n - 4], s[n - 3], s[n - 2], s[n - 1])
		case 26:
			// vvcurveto: dx1? {dya dxb dyb dyc}+
			if n < 4 {
				return .Fail
			}
			k := n & 1
			d := s[0] if k == 1 else 0
			for ; k + 4 <= n; k += 4 {
				cff2_curve(r, d, s[k], s[k + 1], s[k + 2], 0, s[k + 3])
				d = 0
			}
		case 27:
			// hhcurveto: dy1? {dxa dxb dyb dxc}+
			if n < 4 {
				return .Fail
			}
			k := n & 1
			d := s[0] if k == 1 else 0
			for ; k + 4 <= n; k += 4 {
				cff2_curve(r, s[k], d, s[k + 1], s[k + 2], s[k + 3], 0)
				d = 0
			}
		case 30, 31:
			// vhcurveto, hvcurveto: alternating start tangents; the last
			// curve may take a fifth operand for its end
			if n < 4 {
				return .Fail
			}
			horizontal := op == 31
			for k := 0; k + 4 <= n; k += 4 {
				f := s[k + 4] if n - k == 5 else 0
				if horizontal {
					cff2_curve(r, s[k], 0, s[k + 1], s[k + 2], f, s[k + 3])
				} else {
					cff2_curve(r, 0, s[k], s[k + 1], s[k + 2], s[k + 3], f)
				}
				horizontal = !horizontal
			}
		case 1235:
			// flex
			if n < 13 {
				return .Fail
			}
			cff2_curve(r, s[0], s[1], s[2], s[3], s[4], s[5])
			cff2_curve(r, s[6], s[7], s[8], s[9], s[10], s[11])
		case 1234:
			// hflex
			if n < 7 {
				return .Fail
			}
			cff2_curve(r, s[0], 0, s[1], s[2], s[3], 0)
			cff2_curve(r, s[4], 0, s[5], -s[2], s[6], 0)
		case 1236:
			// hflex1
			if n < 9 {
				return .Fail
			}
			cff2_curve(r, s[0], s[1], s[2], s[3], s[4], 0)
			cff2_curve(r, s[5], 0, s[6], s[7], s[8], -(s[1] + s[3] + s[7]))
		case 1237:
			// flex1: the last point moves along the dominant axis only
			if n < 11 {
				return .Fail
			}
			dx := s[0] + s[2] + s[4] + s[6] + s[8]
			dy := s[1] + s[3] + s[5] + s[7] + s[9]
			cff2_curve(r, s[0], s[1], s[2], s[3], s[4], s[5])
			if abs(dx) > abs(dy) {
				cff2_curve(r, s[6], s[7], s[8], s[9], s[10], -dy)
			} else {
				cff2_curve(r, s[6], s[7], s[8], s[9], -dx, s[10])
			}
		case 10, 29:
			// callsubr, callgsubr; the stack carries over
			if n < 1 {
				return .Fail
			}
			subrs := r.local if op == 10 else r.cff.gsubrs
			r.sp -= 1
			sub, ok := cff2_index_get(subrs, cff2_int(s[r.sp]) + cff2_bias(subrs.count))
			if !ok {
				return .Fail
			}
			if e := cff2_run(r, sub, depth + 1); e != .End {
				return e
			}
			continue
		case 1203, 1204, 1205, 1209, 1210, 1211, 1212, 1214, 1215, 1218, 1220, 1221, 1222, 1223, 1224, 1226, 1227, 1228, 1229, 1230:
			if !cff2_arith(r, op) {
				return .Fail
			}
			continue
		case 1200:
			// dotsection (deprecated hint): nothing to draw
		case 11:
			// return (CFF2 drops it, but older tools still emit it)
			return .End
		case 14:
			// endchar, likewise; with adx ady bchar achar (and a width) on
			// the stack, a CFF accented glyph (Type 1's seac)
			if (n == 4 || n == 5) && r.cff.count_size == 2 {
				return .Endchar if cff1_seac(r, s[n - 4], s[n - 3], cff2_int(s[n - 2]), cff2_int(s[n - 1]), depth) else .Fail
			}
			return .Endchar
		case 15:
			// vsindex
			if n < 1 {
				return .Fail
			}
			r.vsindex = cff2_int(s[n - 1])
		case 16:
			// blend: n defaults, then k deltas per default, then n. Each
			// default gains its deltas weighted by the region scalars.
			if n < 1 {
				return .Fail
			}
			count := cff2_int(s[n - 1])
			k, ok := cff2_regions(r.cff, r.vsindex)
			if !ok || count < 0 || count > (n - 1) / (k + 1) {
				return .Fail
			}
			base := n - 1 - count * (k + 1)
			if count > 0 && k > 0 && len(r.coords) > 0 {
				if r.scalars_for != r.vsindex + 1 {
					if !cff2_scalars(r.cff, r.vsindex, r.coords, r.scalars[:k]) {
						return .Fail
					}
					r.scalars_for = r.vsindex + 1
				}
				for j in 0 ..< count {
					deltas := s[base + count + j * k:][:k]
					for d, q in deltas {
						s[base + j] += r.scalars[q] * d
					}
				}
			}
			r.sp = base + count
			continue
		case:
			return .Fail
		}
		r.sp = 0
	}
	return .End
}

// Type 2's arithmetic, storage and conditional operators (CFF2 dropped them),
// on the operand stack, which they leave for the next operator: abs, add,
// sub, div, neg, random, mul, sqrt, drop, exch, index, roll, dup, put, get,
// and, or, not, eq, ifelse. False when operands are missing, a transient
// array index or a roll count is out of range, or a result is not a finite
// number (a division by zero, the root of a negative number, an overflow).
@(private)
cff2_arith :: proc(r: ^Cff2_Run, op: int) -> bool {
	s := &r.stack
	n := r.sp
	switch op {
	case 1209, 1214, 1205, 1226:
		// abs, neg, not, sqrt
		if n < 1 do return false
		a := s[n - 1]
		switch op {
		case 1209: a = abs(a)
		case 1214: a = -a
		case 1205: a = 1 if a == 0 else 0
		case:
			if a < 0 do return false
			a = math.sqrt(a)
		}
		s[n - 1] = a
	case 1203, 1204, 1210, 1211, 1212, 1215, 1224:
		// and, or, add, sub, div, eq, mul
		if n < 2 do return false
		a, b := s[n - 2], s[n - 1]
		v: f32
		switch op {
		case 1203: v = 1 if a != 0 && b != 0 else 0
		case 1204: v = 1 if a != 0 || b != 0 else 0
		case 1210: v = a + b
		case 1211: v = a - b
		case 1212:
			if b == 0 do return false
			v = a / b
		case 1215: v = 1 if a == b else 0
		case:      v = a * b
		}
		if math.is_inf(v) || math.is_nan(v) do return false
		s[n - 2] = v
		r.sp = n - 1
	case 1218:
		// drop
		if n < 1 do return false
		r.sp = n - 1
	case 1227:
		// dup
		if n < 1 || n >= CFF2_MAX_STACK do return false
		s[n] = s[n - 1]
		r.sp = n + 1
	case 1228:
		// exch
		if n < 2 do return false
		s[n - 2], s[n - 1] = s[n - 1], s[n - 2]
	case 1229:
		// index: a copy of the element `i` below it (the top one for i < 0)
		if n < 1 do return false
		i := max(cff2_int(s[n - 1]), 0)
		if i > n - 2 do return false
		s[n - 1] = s[n - 2 - i]
	case 1230:
		// roll: the top `count` elements turn by `shift` toward the top
		if n < 2 do return false
		count, shift := cff2_int(s[n - 2]), cff2_int(s[n - 1])
		r.sp = n - 2
		if count < 0 || count > r.sp do return false
		if count == 0 do return true
		k := (shift % count + count) % count
		elems := s[r.sp - count:r.sp]
		tmp: [CFF2_MAX_STACK]f32
		for v, j in elems do tmp[(j + k) % count] = v
		copy(elems, tmp[:count])
	case 1220:
		// put: value, index
		if n < 2 do return false
		i := cff2_int(s[n - 1])
		if i < 0 || i >= CFF2_TRANSIENT do return false
		r.transient[i] = s[n - 2]
		r.sp = n - 2
	case 1221:
		// get: index
		if n < 1 do return false
		i := cff2_int(s[n - 1])
		if i < 0 || i >= CFF2_TRANSIENT do return false
		s[n - 1] = r.transient[i]
	case 1222:
		// ifelse: s1 s2 v1 v2 leaves s1 when v1 <= v2, else s2
		if n < 4 do return false
		if s[n - 2] > s[n - 1] do s[n - 4] = s[n - 3]
		r.sp = n - 3
	case 1223:
		// random: in (0, 1]
		if n >= CFF2_MAX_STACK do return false
		r.seed = r.seed * 1664525 + 1013904223
		s[n] = f32((r.seed >> 8) + 1) / (1 << 24)
		r.sp = n + 1
	}
	return true
}

// Glyph `glyph`'s advance delta at `coords` from an 'HVAR' or 'VVAR' table
// (the same header: an ItemVariationStore, then the advance width's or
// height's DeltaSetIndexMap), in font units; 0 for anything the table does
// not say or says outside itself. CFF2 outlines have no phantom points to
// carry it, as 'glyf' has in 'gvar' (face_h_advance, vertical_advance).
@(private)
advance_var_delta :: proc(hvar: []byte, glyph: int, coords: []f32) -> f32 {
	delta, ok := advance_var_delta_checked(hvar, glyph, coords)
	return delta if ok else 0
}

@(private)
advance_var_delta_checked :: proc(hvar: []byte, glyph: int, coords: []f32) -> (delta: f32, ok: bool) {
	store_at := cff2_read(hvar, 4, 4) or_return
	map_at := cff2_read(hvar, 8, 4) or_return
	if store_at == 0 || store_at >= len(hvar) || glyph < 0 do return

	vs := hvar[store_at:]
	outer, inner := 0, glyph
	if map_at != 0 {
		// DeltaSetIndexMap: format (0: 16-bit count, 1: 32-bit), entryFormat
		// (bits 0-3: inner index bits - 1, 4-5: entry bytes - 1), count, entries.
		format := cff2_read(hvar, map_at, 1) or_return
		entry_format := cff2_read(hvar, map_at + 1, 1) or_return
		count_size := 2 if format == 0 else 4
		if format > 1 do return
		count := cff2_read(hvar, map_at + 2, count_size) or_return
		if count == 0 do return
		size := (entry_format >> 4 & 3) + 1
		entry := cff2_read(hvar, map_at + 2 + count_size + min(glyph, count - 1) * size, size) or_return
		bits := uint(entry_format & 0xF) + 1
		outer, inner = entry >> bits, entry & (1 << bits - 1)
	}
	groups := cff2_read(vs, 6, 2) or_return
	if outer >= groups do return
	data := cff2_read(vs, 8 + 4 * outer, 4) or_return
	items := cff2_read(vs, data, 2) or_return
	short_count := cff2_read(vs, data + 2, 2) or_return
	regions := cff2_read(vs, data + 4, 2) or_return
	wide := short_count & 0x8000 != 0
	short_count &= 0x7FFF
	if inner >= items || short_count > regions || regions > CFF2_MAX_STACK do return
	small, big := 1, 2
	if wide do small, big = 2, 4
	row_size := big * short_count + small * (regions - short_count)
	row := cff2_slice(vs, data + 6 + 2 * regions + inner * row_size, row_size) or_return
	scalars: [CFF2_MAX_STACK]f32
	table := Cff2{vstore = vs}
	cff2_scalars(&table, outer, coords, scalars[:regions]) or_return
	at := 0
	for r in 0 ..< regions {
		size := big if r < short_count else small
		v := cff2_read(row, at, size) or_return
		at += size
		// Sign-extend.
		bits := uint(8 * size)
		signed := v - (1 << bits if v >= 1 << (bits - 1) else 0)
		delta += scalars[r] * f32(signed)
	}
	return delta, true
}

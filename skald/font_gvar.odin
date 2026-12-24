package skald

import "core:math"
import stbtt "vendor:stb/truetype"

// Outlines and advances of TrueType variable fonts ('glyf' varied by 'gvar')
// at an instance given by normalized axis coordinates; stb_truetype only
// draws the default instance.

@(private)
GVAR_MAX_DEPTH :: 8 // composite nesting
@(private)
GVAR_MAX_LOADS :: 4096 // glyph loads per shape, against exploding composites
@(private)
GVAR_MAX_POINTS :: 65536 // per shape
@(private)
GVAR_MAX_DELTAS :: 1 << 22 // read per shape or advance, against thousands of tuples of thousands of points

@(private)
Gvar :: struct {
	glyf:         []byte,
	loca:         []byte,
	long_loca:    bool, // head.indexToLocFormat 1
	glyphs:       int,
	gvar:         []byte,
	axes:         int,
	shared:       []byte, // shared tuples, `axes` F2DOT14 peaks each
	offsets:      []byte, // GlyphVariationData offsets, one per glyph and one more
	long_offsets: bool,
	var_glyphs:   int, // glyphs with an offset in `offsets`
	array:        int, // glyphVariationDataArrayOffset
	hmtx:         []byte, // nil without hhea/hmtx
	metrics:      int, // hhea.numberOfHMetrics
}

@(private)
Gvar_Point :: struct {
	x, y:  i32,
	flags: u8, // glyf point flags; bit 0: on curve
}

@(private)
Gvar_Load :: struct {
	g:      ^Gvar,
	coords: []f32,
	pts:    [dynamic]Gvar_Point,
	ends:   [dynamic]int, // last point of each contour, indices into `pts`
	loads:  int,
	deltas: int, // read so far (GVAR_MAX_DELTAS)
}

@(private)
Gvar_Component :: struct {
	flags:  int,
	glyph:  int,
	a1, a2: int, // x/y offset, or parent/child point numbers to match
	m:      [4]f32, // 2x2 transform: x' = m[0]x + m[2]y, y' = m[1]x + m[3]y
}

// One glyph's GlyphVariationData, walked tuple by tuple.
@(private)
Gvar_Entry :: struct {
	data:   []byte,
	count:  int, // tuple variation headers left
	header: int, // next TupleVariationHeader
	serial: int, // next tuple's serialized data
	shared: int, // shared packed point numbers; -1: none
}

@(private)
Gvar_Tuple :: struct {
	scalar: f32,
	points: []byte, // packed point numbers
	deltas: []byte, // packed deltas: x for every point, then y
}

@(private)
Gvar_Points :: struct {
	b:     []byte,
	pos:   int,
	count: int, // 0: every point
	run:   int, // numbers left in the current run
	words: bool,
	last:  int,
}

@(private)
Gvar_Deltas :: struct {
	b:    []byte,
	pos:  int,
	run:  int, // values left in the current run
	kind: int, // 0: bytes, 1: words, 2: zeros, 3: longs
}

// `font` is the whole file, `fontstart` the font's table directory offset.
@(private)
gvar_init :: proc(font: []byte, fontstart: int) -> (g: Gvar, ok: bool) {
	g.glyf = sfnt_table(font, fontstart, "glyf") or_return
	g.loca = sfnt_table(font, fontstart, "loca") or_return
	g.gvar = sfnt_table(font, fontstart, "gvar") or_return
	head := sfnt_table(font, fontstart, "head") or_return
	format := sfnt_u16(head, 50) or_return
	if format > 1 {
		return
	}
	g.long_loca = format == 1
	g.glyphs = len(g.loca) / (4 if g.long_loca else 2) - 1
	if maxp, has_maxp := sfnt_table(font, fontstart, "maxp"); has_maxp {
		if n, n_ok := sfnt_u16(maxp, 4); n_ok {
			g.glyphs = min(g.glyphs, n)
		}
	}

	v := g.gvar
	major := sfnt_u16(v, 0) or_return
	if major != 1 {
		return
	}
	g.axes = sfnt_u16(v, 4) or_return
	count := sfnt_u16(v, 6) or_return
	at := sfnt_offset(v, 8) or_return
	if g.axes > 0 && count > len(v) / (2 * g.axes) {
		return
	}
	g.shared = sfnt_slice(v, at, 2 * g.axes * count) or_return
	g.var_glyphs = sfnt_u16(v, 12) or_return
	flags := sfnt_u16(v, 14) or_return
	g.long_offsets = flags & 1 != 0
	g.array = sfnt_offset(v, 16) or_return
	g.offsets = sfnt_slice(v, 20, (g.var_glyphs + 1) * (4 if g.long_offsets else 2)) or_return

	if hhea, has_hhea := sfnt_table(font, fontstart, "hhea"); has_hhea {
		hmtx, has_hmtx := sfnt_table(font, fontstart, "hmtx")
		n, n_ok := sfnt_u16(hhea, 34)
		if has_hmtx && n_ok && n > 0 && n <= len(hmtx) / 4 {
			g.hmtx, g.metrics = hmtx, n
		}
	}
	return g, true
}

// Glyph `glyph`'s outline at `coords` (normalized, one per fvar axis; nil:
// the default instance) in font units, y up, as stbtt_GetGlyphShape
// produces for 'glyf'. Empty for empty glyphs and errors.
@(private)
gvar_glyph_shape :: proc(g: ^Gvar, glyph: int, coords: []f32, allocator := context.allocator) -> []stbtt.vertex {
	context.allocator = allocator
	st := Gvar_Load {
		g      = g,
		coords = coords,
		pts    = make([dynamic]Gvar_Point, 0, 64),
		ends   = make([dynamic]int, 0, 8),
	}
	defer {
		delete(st.pts)
		delete(st.ends)
	}
	if !gvar_load(&st, glyph, 0) || len(st.ends) == 0 {
		return nil
	}
	verts := make([dynamic]stbtt.vertex, 0, len(st.pts) + 2 * len(st.ends))
	first := 0
	for last in st.ends {
		gvar_contour(&verts, st.pts[first:last + 1])
		first = last + 1
	}
	return verts[:]
}

// Glyph `glyph`'s advance width at `coords` in font units: hmtx's plus the
// advance phantom point's delta. A composite's own phantom points count, not
// those of a USE_MY_METRICS component, agreeing with what HVAR gives.
@(private)
gvar_advance :: proc(g: ^Gvar, glyph: int, coords: []f32) -> f32 {
	advance := gvar_hmtx(g, glyph)
	if len(coords) == 0 {
		return advance
	}
	n, ok := gvar_point_count(g, glyph)
	if !ok {
		return advance
	}
	delta, delta_ok := gvar_phantom(g, glyph, coords, n)
	return advance + delta if delta_ok else advance
}

@(private)
gvar_hmtx :: proc(g: ^Gvar, glyph: int) -> f32 {
	if g.metrics == 0 || glyph < 0 {
		return 0
	}
	v, _ := sfnt_u16(g.hmtx, 4 * min(glyph, g.metrics - 1))
	return f32(v)
}

// Glyph `glyph`'s data in 'glyf'; empty for an empty glyph.
@(private)
gvar_glyph :: proc(g: ^Gvar, glyph: int) -> (data: []byte, ok: bool) {
	if glyph < 0 || glyph >= g.glyphs {
		return
	}
	start, end: int
	if g.long_loca {
		start = sfnt_offset(g.loca, 4 * glyph) or_return
		end = sfnt_offset(g.loca, 4 * glyph + 4) or_return
	} else {
		start = sfnt_u16(g.loca, 2 * glyph) or_return
		end = sfnt_u16(g.loca, 2 * glyph + 2) or_return
		start, end = 2 * start, 2 * end
	}
	if end < start {
		return
	}
	return sfnt_slice(g.glyf, start, end - start)
}

// The number of points gvar varies before the phantom points: outline
// points, or components.
@(private)
gvar_point_count :: proc(g: ^Gvar, glyph: int) -> (n: int, ok: bool) {
	data := gvar_glyph(g, glyph) or_return
	if len(data) == 0 {
		return 0, true
	}
	contours := sfnt_i16(data, 0) or_return
	if contours > 0 {
		last := sfnt_u16(data, 10 + 2 * (contours - 1)) or_return
		return last + 1, true
	}
	pos := 10
	for contours < 0 {
		c, next := gvar_component(data, pos) or_return
		n += 1
		pos = next
		if c.flags & 0x20 == 0 {
			break
		}
	}
	return n, true
}

// Glyph `glyph`'s vertical advance delta at `coords` in font units: its top
// origin phantom point's y delta minus its bottom one's (0 when the glyph
// does not parse).
@(private)
gvar_v_advance_delta :: proc(g: ^Gvar, glyph: int, coords: []f32) -> f32 {
	n, ok := gvar_point_count(g, glyph)
	if !ok {
		return 0
	}
	delta, delta_ok := gvar_phantom(g, glyph, coords, n, vertical = true)
	return delta if delta_ok else 0
}

// The advance phantom point's x delta minus the origin phantom point's, for
// a glyph with `n` points before them; `vertical`: the top origin phantom
// point's (n + 2) y delta minus the bottom one's (n + 3).
@(private)
gvar_phantom :: proc(g: ^Gvar, glyph: int, coords: []f32, n: int, vertical := false) -> (delta: f32, ok: bool) {
	e := gvar_entry(g, glyph) or_return
	first := n + 2 if vertical else n
	read := 0
	for e.count > 0 {
		t := gvar_next(g, &e, coords) or_return
		if t.scalar == 0 {
			continue
		}
		p := gvar_points(t.points) or_return
		d := Gvar_Deltas {
			b = t.deltas,
		}
		count := p.count if p.count > 0 else n + 4
		read += count
		if read > GVAR_MAX_DELTAS do return
		a, b: f32
		// The y deltas follow all the x deltas, for the same points.
		for pass in 0 ..= int(vertical) {
			q := p
			for i in 0 ..< count {
				pt := i
				if p.count > 0 {
					pt = gvar_point(&q) or_return
				}
				v := gvar_delta(&d) or_return
				if pass == int(vertical) {
					if pt == first {
						a = v
					} else if pt == first + 1 {
						b = v
					}
				}
			}
		}
		delta += t.scalar * (a - b if vertical else b - a)
	}
	return delta, true
}

@(private)
gvar_load :: proc(st: ^Gvar_Load, glyph, depth: int) -> (ok: bool) {
	st.loads += 1
	if depth > GVAR_MAX_DEPTH || st.loads > GVAR_MAX_LOADS {
		return
	}
	data := gvar_glyph(st.g, glyph) or_return
	if len(data) == 0 {
		return true
	}
	contours := sfnt_i16(data, 0) or_return
	if contours < 0 {
		return gvar_composite(st, glyph, data, depth)
	}
	base, ends := len(st.pts), len(st.ends)
	n := gvar_simple(st, data, contours) or_return
	if len(st.coords) == 0 || n == 0 {
		return true
	}
	buf := make([]f32, 2 * (n + 4))
	defer delete(buf)
	dx, dy := buf[:n + 4], buf[n + 4:]
	pts := st.pts[base:]
	gvar_deltas(st, glyph, pts, st.ends[ends:], base, dx, dy) or_return
	// The origin phantom point (n) moves the glyph's origin: the outline
	// shifts the other way (FreeType's translation by -pp1.x).
	for &p, i in pts {
		p.x = gvar_round(f32(p.x) + dx[i] - dx[n])
		p.y = gvar_round(f32(p.y) + dy[i])
	}
	return true
}

// Appends simple glyph `data`'s points (at the default instance) and
// contours; `n` is its point count.
@(private)
gvar_simple :: proc(st: ^Gvar_Load, data: []byte, contours: int) -> (n: int, ok: bool) {
	ins := sfnt_u16(data, 10 + 2 * contours) or_return
	pos := 12 + 2 * contours + ins
	base := len(st.pts)
	last := -1
	for c in 0 ..< contours {
		end := sfnt_u16(data, 10 + 2 * c) or_return
		if end <= last {
			return
		}
		last = end
		append(&st.ends, base + end)
	}
	n = last + 1
	if base + n > GVAR_MAX_POINTS {
		return
	}
	resize(&st.pts, base + n)
	pts := st.pts[base:]

	flags, repeat: int
	for &p in pts {
		if repeat > 0 {
			repeat -= 1
		} else {
			flags = sfnt_u8(data, pos) or_return
			pos += 1
			if flags & 8 != 0 {
				repeat = sfnt_u8(data, pos) or_return
				pos += 1
			}
		}
		p.flags = u8(flags)
	}
	x: i32
	for &p in pts {
		if p.flags & 2 != 0 {
			d := sfnt_u8(data, pos) or_return
			pos += 1
			x += i32(d) if p.flags & 16 != 0 else -i32(d)
		} else if p.flags & 16 == 0 {
			d := sfnt_i16(data, pos) or_return
			pos += 2
			x += i32(d)
		}
		p.x = x
	}
	y: i32
	for &p in pts {
		if p.flags & 4 != 0 {
			d := sfnt_u8(data, pos) or_return
			pos += 1
			y += i32(d) if p.flags & 32 != 0 else -i32(d)
		} else if p.flags & 32 == 0 {
			d := sfnt_i16(data, pos) or_return
			pos += 2
			y += i32(d)
		}
		p.y = y
	}
	return n, true
}

// The component record at `pos` of composite glyph `data`.
@(private)
gvar_component :: proc(data: []byte, pos: int) -> (c: Gvar_Component, next: int, ok: bool) {
	c.flags = sfnt_u16(data, pos) or_return
	c.glyph = sfnt_u16(data, pos + 2) or_return
	next = pos + 4
	xy := c.flags & 2 != 0 // ARGS_ARE_XY_VALUES
	// Offsets (xy) are signed, point numbers not.
	switch {
	case c.flags & 1 != 0 && xy: 	// ARG_1_AND_2_ARE_WORDS
		c.a1 = sfnt_i16(data, next) or_return
		c.a2 = sfnt_i16(data, next + 2) or_return
	case c.flags & 1 != 0:
		c.a1 = sfnt_u16(data, next) or_return
		c.a2 = sfnt_u16(data, next + 2) or_return
	case xy:
		c.a1 = sfnt_i8(data, next) or_return
		c.a2 = sfnt_i8(data, next + 1) or_return
	case:
		c.a1 = sfnt_u8(data, next) or_return
		c.a2 = sfnt_u8(data, next + 1) or_return
	}
	next += 4 if c.flags & 1 != 0 else 2
	c.m = {1, 0, 0, 1}
	if c.flags & 0x08 != 0 { 	// WE_HAVE_A_SCALE
		s := sfnt_f2dot14(data, next) or_return
		c.m = {s, 0, 0, s}
		next += 2
	} else if c.flags & 0x40 != 0 { 	// WE_HAVE_AN_X_AND_Y_SCALE
		c.m[0] = sfnt_f2dot14(data, next) or_return
		c.m[3] = sfnt_f2dot14(data, next + 2) or_return
		next += 4
	} else if c.flags & 0x80 != 0 { 	// WE_HAVE_A_TWO_BY_TWO
		for &v, k in c.m {
			v = sfnt_f2dot14(data, next + 2 * k) or_return
		}
		next += 8
	}
	return c, next, true
}

// Appends composite glyph `data`'s components, each varied by its own
// deltas, transformed, and offset by its offset plus the composite's delta
// for it.
@(private)
gvar_composite :: proc(st: ^Gvar_Load, glyph: int, data: []byte, depth: int) -> (ok: bool) {
	n := 0
	pos := 10
	for {
		c, next := gvar_component(data, pos) or_return
		n += 1
		pos = next
		if c.flags & 0x20 == 0 { 	// MORE_COMPONENTS
			break
		}
	}
	buf, dx, dy: []f32
	defer delete(buf)
	if len(st.coords) > 0 {
		buf = make([]f32, 2 * (n + 4))
		dx, dy = buf[:n + 4], buf[n + 4:]
		gvar_deltas(st, glyph, nil, nil, 0, dx, dy) or_return
	}

	base := len(st.pts)
	pos = 10
	for i in 0 ..< n {
		c, next := gvar_component(data, pos) or_return
		pos = next
		start := len(st.pts)
		gvar_load(st, c.glyph, depth + 1) or_return
		pts := st.pts[start:]
		m := c.m
		ox, oy: f32
		if c.flags & 2 != 0 {
			ox, oy = f32(c.a1), f32(c.a2)
			if dx != nil {
				ox += f32(gvar_round(dx[i]))
				oy += f32(gvar_round(dy[i]))
			}
			if c.flags & 0x800 != 0 && c.flags & 0x1000 == 0 { 	// SCALED_COMPONENT_OFFSET
				// As FreeType: the lengths of the matrix's rows (xx, xy), (yy, yx).
				ox *= math.sqrt(m[0] * m[0] + m[2] * m[2])
				oy *= math.sqrt(m[3] * m[3] + m[1] * m[1])
			}
		} else {
			// Point matching: the child's point a2 lands on the parent's point a1.
			if c.a1 >= start - base || c.a2 >= len(pts) {
				return
			}
			to, from := st.pts[base + c.a1], pts[c.a2]
			ox = f32(to.x) - (m[0] * f32(from.x) + m[2] * f32(from.y))
			oy = f32(to.y) - (m[1] * f32(from.x) + m[3] * f32(from.y))
		}
		for &p in pts {
			x, y := f32(p.x), f32(p.y)
			p.x = gvar_round(m[0] * x + m[2] * y + ox)
			p.y = gvar_round(m[1] * x + m[3] * y + oy)
		}
	}
	if dx != nil && dx[n] != 0 {
		// The composite's own origin phantom point (n): see gvar_load.
		shift := gvar_round(dx[n])
		for &p in st.pts[base:] do p.x -= shift
	}
	return true
}

// Sums glyph `glyph`'s deltas at `st.coords` into `dx` and `dy`: one per point
// (`pts` for simple glyphs, components for composites) and 4 phantom points.
// `pts` and `ends` (its contours' last points, offset by `base`) infer the
// deltas of points a tuple leaves out; composites pass none.
@(private)
gvar_deltas :: proc(st: ^Gvar_Load, glyph: int, pts: []Gvar_Point, ends: []int, base: int, dx, dy: []f32) -> (ok: bool) {
	e := gvar_entry(st.g, glyph) or_return
	if e.count == 0 {
		return true
	}
	total := len(dx)
	buf := make([]f32, 2 * total)
	defer delete(buf)
	tx, ty := buf[:total], buf[total:]
	touched := make([]bool, total)
	defer delete(touched)
	for e.count > 0 {
		t := gvar_next(st.g, &e, st.coords) or_return
		if t.scalar == 0 {
			continue
		}
		p := gvar_points(t.points) or_return
		st.deltas += 2 * (total + p.count)
		if st.deltas > GVAR_MAX_DELTAS {
			return
		}
		d := Gvar_Deltas {
			b = t.deltas,
		}
		if p.count == 0 {
			for &v in dx {
				delta := gvar_delta(&d) or_return
				v += t.scalar * delta
			}
			for &v in dy {
				delta := gvar_delta(&d) or_return
				v += t.scalar * delta
			}
			continue
		}
		for &v in buf {
			v = 0
		}
		for &v in touched {
			v = false
		}
		q := p // y deltas follow x deltas for the same points
		for _ in 0 ..< p.count {
			pt := gvar_point(&p) or_return
			delta := gvar_delta(&d) or_return
			if pt < total {
				tx[pt] = delta
				touched[pt] = true
			}
		}
		for _ in 0 ..< q.count {
			pt := gvar_point(&q) or_return
			delta := gvar_delta(&d) or_return
			if pt < total {
				ty[pt] = delta
			}
		}
		first := 0
		for end in ends {
			last := end - base
			gvar_iup(pts, tx, touched, first, last, false)
			gvar_iup(pts, ty, touched, first, last, true)
			first = last + 1
		}
		for i in 0 ..< total {
			dx[i] += t.scalar * tx[i]
			dy[i] += t.scalar * ty[i]
		}
	}
	return true
}

// Infers the deltas `d` of contour first..last's untouched points from the
// touched ones around them (x, or y when `y`).
@(private)
gvar_iup :: proc(pts: []Gvar_Point, d: []f32, touched: []bool, first, last: int, y: bool) {
	start := -1
	for i in first ..= last {
		if touched[i] {
			start = i
			break
		}
	}
	if start < 0 {
		return
	}
	a := start
	for {
		b := first if a == last else a + 1
		for !touched[b] {
			b = first if b == last else b + 1
		}
		ca, cb := gvar_iup_coord(pts[a], y), gvar_iup_coord(pts[b], y)
		for k := first if a == last else a + 1; k != b; k = first if k == last else k + 1 {
			d[k] = gvar_interp(gvar_iup_coord(pts[k], y), ca, cb, d[a], d[b])
		}
		a = b
		if a == start {
			break
		}
	}
}

@(private)
gvar_iup_coord :: proc(p: Gvar_Point, y: bool) -> f32 {
	return f32(p.y) if y else f32(p.x)
}

@(private)
gvar_interp :: proc(c, ca, cb, da, db: f32) -> f32 {
	if ca == cb {
		return da if da == db else 0
	}
	lo, hi, dlo, dhi := ca, cb, da, db
	if ca > cb {
		lo, hi, dlo, dhi = cb, ca, db, da
	}
	if c <= lo {
		return dlo
	}
	if c >= hi {
		return dhi
	}
	return dlo + (c - lo) * (dhi - dlo) / (hi - lo)
}

@(private)
gvar_entry :: proc(g: ^Gvar, glyph: int) -> (e: Gvar_Entry, ok: bool) {
	if glyph < 0 || glyph >= g.var_glyphs {
		return {}, true
	}
	start, end: int
	if g.long_offsets {
		start = sfnt_offset(g.offsets, 4 * glyph) or_return
		end = sfnt_offset(g.offsets, 4 * glyph + 4) or_return
	} else {
		start = sfnt_u16(g.offsets, 2 * glyph) or_return
		end = sfnt_u16(g.offsets, 2 * glyph + 2) or_return
		start, end = 2 * start, 2 * end
	}
	if end < start {
		return
	}
	if end == start {
		return {}, true
	}
	e.data = sfnt_slice(g.gvar, g.array + start, end - start) or_return
	tvc := sfnt_u16(e.data, 0) or_return
	off := sfnt_u16(e.data, 2) or_return
	if off > len(e.data) {
		return
	}
	e.count = tvc & 0x0FFF
	e.header = 4
	e.serial = off
	e.shared = -1
	if tvc & 0x8000 != 0 { 	// SHARED_POINT_NUMBERS
		p := gvar_points(e.data[off:]) or_return
		e.shared = off
		e.serial = off + (gvar_points_end(p) or_return)
	}
	return e, true
}

// The next tuple of `e`, with its scalar at `coords`; its points and deltas
// are only set when the scalar isn't 0.
@(private)
gvar_next :: proc(g: ^Gvar, e: ^Gvar_Entry, coords: []f32) -> (t: Gvar_Tuple, ok: bool) {
	e.count -= 1
	size := sfnt_u16(e.data, e.header) or_return
	index := sfnt_u16(e.data, e.header + 2) or_return
	at := e.header + 4
	span := 2 * g.axes
	peak, start, end: []byte
	if index & 0x8000 != 0 { 	// EMBEDDED_PEAK_TUPLE
		peak = sfnt_slice(e.data, at, span) or_return
		at += span
	} else {
		peak = sfnt_slice(g.shared, (index & 0x0FFF) * span, span) or_return
	}
	if index & 0x4000 != 0 { 	// INTERMEDIATE_REGION
		start = sfnt_slice(e.data, at, span) or_return
		end = sfnt_slice(e.data, at + span, span) or_return
		at += 2 * span
	}
	e.header = at
	data := sfnt_slice(e.data, e.serial, size) or_return
	e.serial += size
	t.scalar = gvar_scalar(peak, start, end, coords)
	if t.scalar == 0 {
		return t, true
	}
	if index & 0x2000 != 0 { 	// PRIVATE_POINT_NUMBERS
		p := gvar_points(data) or_return
		t.points = data
		t.deltas = data[gvar_points_end(p) or_return:]
	} else {
		if e.shared < 0 {
			return
		}
		t.points, t.deltas = e.data[e.shared:], data
	}
	return t, true
}

// A tuple's scalar at `coords`: the product of its per-axis factors.
// `start`/`end` are nil without an intermediate region.
@(private)
gvar_scalar :: proc(peak, start, end: []byte, coords: []f32) -> f32 {
	scalar: f32 = 1
	for a in 0 ..< len(peak) / 2 {
		p, _ := sfnt_f2dot14(peak, 2 * a)
		if p == 0 {
			continue
		}
		lo, hi := min(p, 0), max(p, 0)
		if start != nil {
			lo, _ = sfnt_f2dot14(start, 2 * a)
			hi, _ = sfnt_f2dot14(end, 2 * a)
			// Malformed or zero-spanning regions don't constrain.
			if lo > p || p > hi || (lo < 0 && hi > 0) {
				continue
			}
		}
		v := coords[a] if a < len(coords) else 0
		if v == p {
			continue
		}
		if v <= lo || v >= hi {
			return 0
		}
		scalar *= (v - lo) / (p - lo) if v < p else (hi - v) / (hi - p)
	}
	return scalar
}

// Packed point numbers at the start of `b`.
@(private)
gvar_points :: proc(b: []byte) -> (p: Gvar_Points, ok: bool) {
	p.b = b
	p.count = sfnt_u8(b, 0) or_return
	p.pos = 1
	if p.count & 0x80 != 0 {
		lo := sfnt_u8(b, 1) or_return
		p.count = (p.count & 0x7F) << 8 | lo
		p.pos = 2
	}
	return p, true
}

@(private)
gvar_point :: proc(p: ^Gvar_Points) -> (pt: int, ok: bool) {
	if p.run == 0 {
		control := sfnt_u8(p.b, p.pos) or_return
		p.pos += 1
		p.run = (control & 0x7F) + 1
		p.words = control & 0x80 != 0 // POINTS_ARE_WORDS
	}
	size := 2 if p.words else 1
	d := sfnt_uint(p.b, p.pos, size) or_return
	p.pos += size
	p.run -= 1
	p.last += d
	return p.last, true
}

// Where the packed point numbers `p` end.
@(private)
gvar_points_end :: proc(p: Gvar_Points) -> (pos: int, ok: bool) {
	q := p
	for _ in 0 ..< q.count {
		gvar_point(&q) or_return
	}
	return q.pos, true
}

@(private)
gvar_delta :: proc(d: ^Gvar_Deltas) -> (v: f32, ok: bool) {
	if d.run == 0 {
		control := sfnt_u8(d.b, d.pos) or_return
		d.pos += 1
		d.run = (control & 0x3F) + 1
		d.kind = control >> 6 // DELTAS_ARE_ZERO 0x80, DELTAS_ARE_WORDS 0x40, both: longs
	}
	d.run -= 1
	switch d.kind {
	case 0:
		u := sfnt_i8(d.b, d.pos) or_return
		d.pos += 1
		return f32(u), true
	case 1:
		u := sfnt_i16(d.b, d.pos) or_return
		d.pos += 2
		return f32(u), true
	case 2:
		return 0, true
	}
	u := sfnt_i32(d.b, d.pos) or_return
	d.pos += 4
	return f32(u), true
}

@(private)
gvar_round :: proc(v: f32) -> i32 {
	return i32(clamp(math.floor(v + 0.5), -(1 << 24), 1 << 24))
}

// Contour `c` as stb_truetype draws 'glyf' contours: quadratic curves with
// implied on-curve midpoints, closed back to the start.
@(private)
gvar_contour :: proc(verts: ^[dynamic]stbtt.vertex, c: []Gvar_Point) {
	sx, sy := c[0].x, c[0].y
	scx, scy, cx, cy: i32
	i := 0
	start_off := c[0].flags & 1 == 0 && len(c) > 1
	if start_off {
		scx, scy = c[0].x, c[0].y
		if c[1].flags & 1 == 0 {
			sx, sy = (c[0].x + c[1].x) >> 1, (c[0].y + c[1].y) >> 1
		} else {
			sx, sy = c[1].x, c[1].y
			i = 1
		}
	}
	gvar_emit(verts, .vmove, sx, sy, 0, 0)
	was_off := false
	for p in c[i + 1:] {
		if p.flags & 1 == 0 {
			if was_off {
				gvar_emit(verts, .vcurve, (cx + p.x) >> 1, (cy + p.y) >> 1, cx, cy)
			}
			cx, cy = p.x, p.y
			was_off = true
		} else {
			if was_off {
				gvar_emit(verts, .vcurve, p.x, p.y, cx, cy)
			} else {
				gvar_emit(verts, .vline, p.x, p.y, 0, 0)
			}
			was_off = false
		}
	}
	if start_off {
		if was_off {
			gvar_emit(verts, .vcurve, (cx + scx) >> 1, (cy + scy) >> 1, cx, cy)
		}
		gvar_emit(verts, .vcurve, sx, sy, scx, scy)
	} else if was_off {
		gvar_emit(verts, .vcurve, sx, sy, cx, cy)
	} else {
		gvar_emit(verts, .vline, sx, sy, 0, 0)
	}
}

@(private)
gvar_emit :: proc(verts: ^[dynamic]stbtt.vertex, type: stbtt.vmove, x, y, cx, cy: i32) {
	append(verts, stbtt.vertex {
		x = stbtt.vertex_type(clamp(x, -32768, 32767)),
		y = stbtt.vertex_type(clamp(y, -32768, 32767)),
		cx = stbtt.vertex_type(clamp(cx, -32768, 32767)),
		cy = stbtt.vertex_type(clamp(cy, -32768, 32767)),
		type = u8(type),
	})
}

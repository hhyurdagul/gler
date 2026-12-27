package gler_svg

import "core:slice"
import raster "../../raster"

// Shapes as segments (raster.Path_Seg) in subpaths, open or closed: what
// is filled (every subpath closed) and stroked (caps at an open one's
// ends).

Subpath :: struct {
	first, count: int, // its segments in Shape.segs
	start:        [2]f32,
	closed:       bool,
}

Shape :: struct {
	segs:        [dynamic]raster.Path_Seg,
	subs:        [dynamic]Subpath,
	cur:         [2]f32,
	full:        bool, // MAX_SEGMENTS reached: what came after was dropped
	path_length: f32, // what the author says its length is (pathLength): dashes are given in it; 0 = not said
}

// The most segments a shape keeps (each flattens into at most
// raster.PATH_MAX_LINES lines).
MAX_SEGMENTS :: 1 << 16

// Empties `sh` for the next shape (its memory, temporary, is kept).
@(private)
shape_clear :: proc(sh: ^Shape) {
	if sh.segs == nil {
		sh.segs = make([dynamic]raster.Path_Seg, 0, 16, context.temp_allocator)
		sh.subs = make([dynamic]Subpath, 0, 4, context.temp_allocator)
	}
	clear(&sh.segs)
	clear(&sh.subs)
	sh.cur, sh.full, sh.path_length = {}, false, 0
}

@(private)
move_to :: proc(sh: ^Shape, p: [2]f32) {
	append(&sh.subs, Subpath{first = len(sh.segs), start = p})
	sh.cur = p
}

@(private)
add_seg :: proc(sh: ^Shape, s: raster.Path_Seg) -> bool {
	if len(sh.segs) >= MAX_SEGMENTS {
		sh.full = true
		return false
	}
	if len(sh.subs) == 0 do move_to(sh, s.p[0])
	append(&sh.segs, s)
	sh.subs[len(sh.subs) - 1].count += 1
	return true
}

@(private)
line_to :: proc(sh: ^Shape, p: [2]f32) {
	add_seg(sh, {kind = .Line, p = {sh.cur, p, {}, {}}})
	sh.cur = p
}

@(private)
cubic_to :: proc(sh: ^Shape, p1, p2, p3: [2]f32) {
	add_seg(sh, {kind = .Cubic, p = {sh.cur, p1, p2, p3}})
	sh.cur = p3
}

@(private)
arc_to :: proc(sh: ^Shape, p: [2]f32, rx, ry, rotation: f32, large, sweep: bool) {
	buf: [1]raster.Path_Seg // (path_arc gives one segment at most)
	arcs := slice.into_dynamic(buf[:])
	raster.path_arc(&arcs, sh.cur, p, abs(rx), abs(ry), rotation, large, sweep)
	for a in arcs do add_seg(sh, a)
	if len(arcs) == 0 && len(sh.subs) > 0 do add_seg(sh, {kind = .Line, p = {sh.cur, p, {}, {}}}) // a == p: a zero length segment, for caps
	sh.cur = p
}

@(private)
close_path :: proc(sh: ^Shape) {
	if len(sh.subs) == 0 do return
	sp := &sh.subs[len(sh.subs) - 1]
	sp.closed = true
	// (One moved to and closed at once is a line of no length, for caps.)
	moved := sp.count == 0 && !(len(sh.subs) > 1 && sh.subs[len(sh.subs) - 2].closed)
	if sh.cur != sp.start || moved do line_to(sh, sp.start)
	sh.cur = sp.start
	// What follows without a moveto starts at the same point.
	append(&sh.subs, Subpath{first = len(sh.segs), start = sp.start})
}

// SVG path data into `sh`, up to its first error (as SVG renders it).
@(private)
parse_path_data :: proc(sh: ^Shape, d: string) {
	s := d
	cmd: u8
	last: u8 // the previous command, for S/T's reflected control point
	ctrl: [2]f32
	for {
		skip_space(&s, false)
		if len(s) == 0 || sh.full do return
		ch := s[0]
		if (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') {
			cmd = ch
			s = s[1:]
		} else if cmd == 0 || cmd == 'Z' || cmd == 'z' {
			return // numbers with no command, or after Z: an error
		} else if cmd == 'M' {
			cmd = 'L' // numbers after M are lines
		} else if cmd == 'm' {
			cmd = 'l'
		}
		if len(sh.subs) == 0 && cmd != 'M' && cmd != 'm' do return // path data starts with a moveto
		rel := cmd >= 'a'
		base := sh.cur if rel else [2]f32{}
		upper := cmd - 32 if rel else cmd
		read :: proc(s: ^string, n: int) -> (v: [7]f32, ok: bool) {
			for k in 0 ..< n {
				skip_space(s)
				v[k] = scan_number(s) or_return
			}
			return v, true
		}
		switch upper {
		case 'Z':
			close_path(sh)
		case 'M':
			v, ok := read(&s, 2)
			if !ok do return
			move_to(sh, base + {v[0], v[1]})
		case 'L':
			v, ok := read(&s, 2)
			if !ok do return
			line_to(sh, base + {v[0], v[1]})
		case 'H':
			v, ok := read(&s, 1)
			if !ok do return
			line_to(sh, {base.x + v[0], sh.cur.y})
		case 'V':
			v, ok := read(&s, 1)
			if !ok do return
			line_to(sh, {sh.cur.x, base.y + v[0]})
		case 'C', 'S', 'Q', 'T':
			n := 6 if upper == 'C' else 4 if upper == 'S' || upper == 'Q' else 2
			v, ok := read(&s, n)
			if !ok do return
			p0 := sh.cur
			reflected := p0
			prev := last - 32 if last >= 'a' else last
			if (upper == 'S' && (prev == 'C' || prev == 'S')) || (upper == 'T' && (prev == 'Q' || prev == 'T')) do reflected = 2 * p0 - ctrl
			p1, p2, p3: [2]f32
			switch upper {
			case 'C': p1, p2, p3 = base + {v[0], v[1]}, base + {v[2], v[3]}, base + {v[4], v[5]}
			case 'S': p1, p2, p3 = reflected, base + {v[0], v[1]}, base + {v[2], v[3]}
			case 'Q', 'T':
				q := base + [2]f32{v[0], v[1]} if upper == 'Q' else reflected
				p3 = base + ([2]f32{v[2], v[3]} if upper == 'Q' else [2]f32{v[0], v[1]})
				p1, p2 = p0 + (q - p0) * 2 / 3, p3 + (q - p3) * 2 / 3
				ctrl = q
			}
			if upper == 'C' || upper == 'S' do ctrl = p2
			cubic_to(sh, p1, p2, p3)
		case 'A':
			v: [7]f32
			for k in 0 ..< 3 {
				skip_space(&s)
				ok: bool
				v[k], ok = scan_number(&s)
				if !ok do return
			}
			flags: [2]bool
			for k in 0 ..< 2 {
				skip_space(&s)
				if len(s) == 0 || (s[0] != '0' && s[0] != '1') do return
				flags[k] = s[0] == '1'
				s = s[1:]
			}
			for k in 5 ..< 7 {
				skip_space(&s)
				ok: bool
				v[k], ok = scan_number(&s)
				if !ok do return
			}
			arc_to(sh, base + {v[5], v[6]}, v[0], v[1], v[2], flags[0], flags[1])
		case:
			return
		}
		last = cmd
		skip_space(&s)
	}
}

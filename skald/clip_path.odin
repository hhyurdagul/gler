package skald

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strconv"
import "core:strings"
import css "css"
import raster "raster"

// CSS clip-path: a basic shape (or a box's rounded shape) the box and its
// contents are clipped to, painted into the box's group mask (mask.odin);
// the pointer passes through where it clips.

Clip_Ref :: distinct u32 // UI.clip_shapes index + 1; 0: none

Clip_Kind :: enum u8 {
	Box,
	Inset,
	Rect,
	Xywh,
	Circle,
	Ellipse,
	Polygon,
	Path,
}

// Lengths keep their units (resolved against the reference box at paint).
Clip_Shape :: struct {
	kind:    Clip_Kind,
	box:     Bg_Box, // the reference box
	v:       [4]Length, // inset/rect: top right bottom left (rect: Auto for auto); xywh: x y w h; circle: r; ellipse: rx ry (Auto: value 0 closest-side, 1 farthest-side)
	radius:  [4][2]Length, // `round` corners
	at:      [2]Bg_Offset, // circle and ellipse centers
	evenodd: bool,
	points:  [][2]Length, // polygon
	path:    []Path_Seg, // path (px in the reference box), flattened at the size it is drawn at
	transient: bool, // made by a transition or animation: swept when no style holds it
}

// A segment of a path as parsed (parse_path): a line, a cubic curve
// (quadratic ones raised to cubic) or an elliptical arc (by its center),
// flattened into lines where it is drawn, by the size it shows at
// (flatten_path). Each subpath ends with the line that closes it.
Path_Seg :: struct {
	kind: enum u8 {
		Line,
		Cubic,
		Arc,
	},
	p:    [4][2]f32, // line: from, to; cubic: its points; arc: from, to, its center, its radii
	arc:  [3]f32, // arc: its rotation, the angle it starts at and the angle it turns (radians)
}

// How far (device px) a flattened curve may stray from the curve: an arc
// of radius r takes a line per 2·acos(1 − PATH_TOLERANCE / r) of turn, a
// cubic the lines Wang's formula gives (its second differences); a curve
// takes at most PATH_MAX_LINES.
@(private)
PATH_TOLERANCE :: 0.125
@(private)
PATH_MAX_LINES :: 256

@(private)
CLIP_BOX_OPTIONS := []Keyword_Option {
	{"border-box", u8(Bg_Box.Border_Box)},
	{"padding-box", u8(Bg_Box.Padding_Box)},
	{"content-box", u8(Bg_Box.Content_Box)},
	{"margin-box", u8(Bg_Box.Margin_Box)},
	{"fill-box", u8(Bg_Box.Border_Box)},
	{"stroke-box", u8(Bg_Box.Border_Box)},
	{"view-box", u8(Bg_Box.Border_Box)},
}

@(private)
clip_destroy :: proc(ui: ^UI) {
	for sh in ui.clip_shapes {
		delete(sh.points, ui.allocator)
		delete(sh.path, ui.allocator)
	}
	delete(ui.clip_shapes)
}

// `none`, or a basic shape and/or a reference box.
@(private)
parse_clip_path :: proc(ui: ^UI, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	if len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "none" {
		append(out, Prop_Value{.Clip_Path, Clip_Ref(0)})
		return ""
	}
	sh := Clip_Shape{kind = .Box, box = .Border_Box}
	have_shape, have_box := false, false
	for c in comps {
		if c.tok.kind == .Url || (c.tok.kind == .Function && strings.to_lower(c.tok.text, context.temp_allocator) == "url") {
			return "'clip-path' with url() (SVG clip paths) is not supported"
		}
		if c.tok.kind == .Ident {
			v, err := parse_keyword(c, "clip-path", CLIP_BOX_OPTIONS)
			if err != "" do return err
			if have_box do return "'clip-path' takes one reference box"
			sh.box, have_box = Bg_Box(v.(Keyword)), true
			continue
		}
		if c.tok.kind != .Function do return fmt.tprintf("invalid value %s in 'clip-path' (expected none, a basic shape or a box)", css.token_string(c.tok))
		if have_shape do return "'clip-path' takes one basic shape"
		if err := parse_basic_shape(c, &sh); err != "" do return err
		have_shape = true
	}
	append(out, Prop_Value{.Clip_Path, intern_clip_shape(ui, sh)})
	return ""
}

// The reference of shape `sh` (copied when it is new).
@(private)
intern_clip_shape :: proc(ui: ^UI, sh: Clip_Shape) -> Clip_Ref {
	// A value that uses var() is parsed again on every restyle: reuse an
	// equal shape instead of growing the UI's storage each time.
	sh := sh
	h := content_hash(&sh)
	if k, found := list_find(&ui.pools.lists.clip, h, ui.clip_shapes[:], sh, same_clip_shape); found do return Clip_Ref(k + 1)
	owned := sh
	owned.points = clone_slice(sh.points, ui.allocator)
	owned.path = clone_slice(sh.path, ui.allocator)
	if ui.clip_shapes == nil do ui.clip_shapes = make([dynamic]Clip_Shape, ui.allocator)
	idx := len(ui.clip_shapes)
	if t := &ui.pools.clip_transient; owned.transient {
		t.live += 1
		if n := len(t.free); n > 0 {
			idx = int(pop(&t.free))
			ui.clip_shapes[idx] = owned
		} else do append(&ui.clip_shapes, owned)
	} else do append(&ui.clip_shapes, owned)
	list_note(&ui.pools.lists.clip, h, idx, ui.allocator)
	return Clip_Ref(idx + 1)
}

@(private)
same_clip_shape :: proc(a, b: Clip_Shape) -> bool {
	return(
		a.kind == b.kind && a.box == b.box && a.v == b.v && a.radius == b.radius && a.at == b.at && a.evenodd == b.evenodd && a.transient == b.transient &&
		same_slice(a.points, b.points) && same_slice(a.path, b.path)
	)
}

@(private)
parse_basic_shape :: proc(c: Component, sh: ^Clip_Shape) -> string {
	fn := c.tok.text
	name := strings.to_lower(fn, context.temp_allocator)
	args, serr := split_components(c.args)
	if serr != "" do return serr
	length :: proc(c: Component, fn: string, negative: bool) -> (Length, string) {
		if c.tok.kind == .Number && c.tok.num == 0 do return {0, .Px}, ""
		allow: Length_Allows = {.Percent}
		if negative do allow += {.Negative}
		return parse_length(c, fn, allow)
	}
	// The part before `round`, and the radii after it.
	rounded :: proc(args: []Component, sh: ^Clip_Shape, fn: string) -> ([]Component, string) {
		for a, k in args do if a.tok.kind == .Ident && a.tok.text == "round" {
			tmp := make([dynamic]Prop_Value, context.temp_allocator)
			if err := parse_radius(args[k + 1:], &tmp); err != "" do return nil, fmt.tprintf("%s (in '%s()')", err, fn)
			for pv, j in tmp do sh.radius[j] = {pv.value.(Length_Pair)[0], pv.value.(Length_Pair)[1]}
			return args[:k], ""
		}
		return args, ""
	}
	switch name {
	case "inset":
		sh.kind = .Inset
		vals, err := rounded(args, sh, fn)
		if err != "" do return err
		if len(vals) < 1 || len(vals) > 4 do return "'inset()' takes one to four lengths, then optionally 'round' and radii"
		for a, k in vals {
			sh.v[k], err = length(a, fn, true)
			if err != "" do return err
		}
		expand_sides(&sh.v, len(vals))
	case "rect", "xywh":
		sh.kind = .Rect if name == "rect" else .Xywh
		vals, err := rounded(args, sh, fn)
		if err != "" do return err
		if len(vals) != 4 do return fmt.tprintf("'%s()' takes four values, then optionally 'round' and radii", fn)
		for a, k in vals {
			if name == "rect" && a.tok.kind == .Ident && a.tok.text == "auto" {
				sh.v[k] = {0, .Auto}
				continue
			}
			sh.v[k], err = length(a, fn, name == "rect" || k < 2)
			if err != "" do return err
		}
	case "circle", "ellipse":
		sh.kind = .Circle if name == "circle" else .Ellipse
		sh.at = {{pct = 50}, {pct = 50}}
		sh.v = {{0, .Auto}, {0, .Auto}, {}, {}}
		radii := args
		for a, k in args do if a.tok.kind == .Ident && a.tok.text == "at" {
			radii = args[:k]
			pos, err := parse_bg_position(args[k + 1:], fn)
			if err != "" do return err
			sh.at = pos
			break
		}
		want := 1 if name == "circle" else 2
		if len(radii) != 0 && len(radii) != want do return fmt.tprintf("'%s()' takes %s, then optionally 'at' and a position", fn, "a radius" if want == 1 else "two radii")
		for a, k in radii {
			if a.tok.kind == .Ident && (a.tok.text == "closest-side" || a.tok.text == "farthest-side") {
				sh.v[k] = {0 if a.tok.text == "closest-side" else 1, .Auto}
				continue
			}
			l, err := length(a, fn, false)
			if err != "" do return err
			sh.v[k] = l
		}
		if name == "circle" do sh.v[1] = sh.v[0]
	case "polygon":
		sh.kind = .Polygon
		items := split_commas(args)
		if len(items) > 0 && len(items[0]) == 1 && items[0][0].tok.kind == .Ident {
			rule := items[0][0].tok.text
			if rule != "nonzero" && rule != "evenodd" do return fmt.tprintf("invalid fill rule '%s' in 'polygon()' (expected nonzero or evenodd)", rule)
			sh.evenodd = rule == "evenodd"
			items = items[1:]
		}
		if len(items) < 3 do return "'polygon()' takes at least three points"
		pts := make([dynamic][2]Length, context.temp_allocator)
		for it in items {
			if len(it) != 2 do return "each 'polygon()' point is two lengths: x y"
			x, ex := length(it[0], fn, true)
			if ex != "" do return ex
			y, ey := length(it[1], fn, true)
			if ey != "" do return ey
			append(&pts, [2]Length{x, y})
		}
		sh.points = pts[:]
	case "path":
		sh.kind = .Path
		items := split_commas(args)
		if len(items) == 2 && len(items[0]) == 1 && items[0][0].tok.kind == .Ident {
			rule := items[0][0].tok.text
			if rule != "nonzero" && rule != "evenodd" do return fmt.tprintf("invalid fill rule '%s' in 'path()' (expected nonzero or evenodd)", rule)
			sh.evenodd = rule == "evenodd"
			items = items[1:]
		}
		if len(items) != 1 || len(items[0]) != 1 || items[0][0].tok.kind != .String do return "'path()' takes an optional fill rule and a string of path data"
		path, err := parse_path(items[0][0].tok.text)
		if err != "" do return err
		sh.path = path
	case:
		return fmt.tprintf("unknown basic shape '%s()' (expected inset, rect, xywh, circle, ellipse, polygon or path)", fn)
	}
	return ""
}

// Comma-separated groups of components.
@(private)
split_commas :: proc(comps: []Component) -> [][]Component {
	out := make([dynamic][]Component, context.temp_allocator)
	start := 0
	for c, k in comps do if c.tok.kind == .Comma {
		append(&out, comps[start:k])
		start = k + 1
	}
	if start < len(comps) || len(out) > 0 do append(&out, comps[start:])
	return out[:]
}

// SVG path data as the segments of its subpaths, each closed
// (temp-allocated).
@(private)
parse_path :: proc(d: string) -> (path: []Path_Seg, err: string) {
	out := make([dynamic]Path_Seg, context.temp_allocator)
	i := 0
	skip :: proc(d: string, i: ^int) {
		for i^ < len(d) && (d[i^] == ' ' || d[i^] == ',' || d[i^] == '\t' || d[i^] == '\n' || d[i^] == '\r') do i^ += 1
	}
	number :: proc(d: string, i: ^int) -> (f32, bool) {
		skip(d, i)
		start := i^
		if i^ < len(d) && (d[i^] == '-' || d[i^] == '+') do i^ += 1
		dot, digits := false, false
		for i^ < len(d) {
			ch := d[i^]
			if ch >= '0' && ch <= '9' {
				digits = true
			} else if ch == '.' && !dot {
				dot = true
			} else do break
			i^ += 1
		}
		if digits && i^ < len(d) && (d[i^] == 'e' || d[i^] == 'E') {
			j := i^ + 1
			if j < len(d) && (d[j] == '-' || d[j] == '+') do j += 1
			if j < len(d) && d[j] >= '0' && d[j] <= '9' {
				i^ = j
				for i^ < len(d) && d[i^] >= '0' && d[i^] <= '9' do i^ += 1
			}
		}
		if !digits do return 0, false
		v, ok := strconv.parse_f32(d[start:i^])
		return clamp_length(v), ok // like any length: an infinity or NaN breaks the arcs and edges
	}
	flag :: proc(d: string, i: ^int) -> (bool, bool) {
		skip(d, i)
		if i^ < len(d) && (d[i^] == '0' || d[i^] == '1') {
			i^ += 1
			return d[i^ - 1] == '1', true
		}
		return false, false
	}
	line :: proc(out: ^[dynamic]Path_Seg, a, b: [2]f32) {
		if a != b do append(out, Path_Seg{kind = .Line, p = {a, b, {}, {}}})
	}
	cur, start, ctrl: [2]f32
	cmd: u8
	last: u8 // the previous command, for S/T's reflected control point
	for {
		skip(d, &i)
		if i >= len(d) do break
		ch := d[i]
		if (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') {
			cmd = ch
			i += 1
		} else if cmd == 0 {
			return nil, "path data must start with a command"
		} else if cmd == 'Z' || cmd == 'z' {
			// Z takes no numbers, so nothing can repeat it (the grammar wants a
			// command next); without this the loop would never consume them.
			return nil, "path data: a number after 'Z' (a new subpath starts with 'M')"
		} else if cmd == 'M' {
			cmd = 'L' // numbers after M are lines
		} else if cmd == 'm' {
			cmd = 'l'
		}
		rel := cmd >= 'a'
		base := cur if rel else [2]f32{}
		upper := cmd - 32 if rel else cmd
		read :: proc(d: string, i: ^int, n: int) -> (v: [7]f32, ok: bool) {
			for k in 0 ..< n {
				v[k] = number(d, i) or_return
			}
			return v, true
		}
		switch upper {
		case 'Z':
			line(&out, cur, start)
			cur = start
		case 'M':
			v, ok := read(d, &i, 2)
			if !ok do return nil, "'M' takes x y"
			line(&out, cur, start) // close the subpath before
			cur = base + {v[0], v[1]}
			start = cur
		case 'L':
			v, ok := read(d, &i, 2)
			if !ok do return nil, "'L' takes x y"
			p := base + {v[0], v[1]}
			line(&out, cur, p)
			cur = p
		case 'H':
			v, ok := read(d, &i, 1)
			if !ok do return nil, "'H' takes x"
			p := [2]f32{base.x + v[0], cur.y}
			line(&out, cur, p)
			cur = p
		case 'V':
			v, ok := read(d, &i, 1)
			if !ok do return nil, "'V' takes y"
			p := [2]f32{cur.x, base.y + v[0]}
			line(&out, cur, p)
			cur = p
		case 'C', 'S', 'Q', 'T':
			n := 6 if upper == 'C' else 4 if upper == 'S' || upper == 'Q' else 2
			v, ok := read(d, &i, n)
			if !ok do return nil, fmt.tprintf("'%c' takes %d numbers", upper, n)
			reflected := cur
			prev := last - 32 if last >= 'a' else last
			if (upper == 'S' && (prev == 'C' || prev == 'S')) || (upper == 'T' && (prev == 'Q' || prev == 'T')) do reflected = 2 * cur - ctrl
			p0 := cur
			p1, p2, p3: [2]f32
			switch upper {
			case 'C': p1, p2, p3 = base + {v[0], v[1]}, base + {v[2], v[3]}, base + {v[4], v[5]}
			case 'S': p1, p2, p3 = reflected, base + {v[0], v[1]}, base + {v[2], v[3]}
			case 'Q':
				q := base + [2]f32{v[0], v[1]}
				p3 = base + {v[2], v[3]}
				p1, p2 = p0 + (q - p0) * 2 / 3, p3 + (q - p3) * 2 / 3
				ctrl = q
			case 'T':
				q := reflected
				p3 = base + {v[0], v[1]}
				p1, p2 = p0 + (q - p0) * 2 / 3, p3 + (q - p3) * 2 / 3
				ctrl = q
			}
			if upper == 'C' || upper == 'S' do ctrl = p2
			append(&out, Path_Seg{kind = .Cubic, p = {p0, p1, p2, p3}})
			cur = p3
		case 'A':
			v: [7]f32
			ok := true
			for k in 0 ..< 3 {
				v[k], ok = number(d, &i)
				if !ok do return nil, "'A' takes rx ry rotation large-arc sweep x y"
			}
			large, ok1 := flag(d, &i)
			sweep, ok2 := flag(d, &i)
			if !ok1 || !ok2 do return nil, "'A' takes rx ry rotation large-arc sweep x y"
			for k in 5 ..< 7 {
				v[k], ok = number(d, &i)
				if !ok do return nil, "'A' takes rx ry rotation large-arc sweep x y"
			}
			p := base + [2]f32{v[5], v[6]}
			arc(&out, cur, p, abs(v[0]), abs(v[1]), v[2], large, sweep)
			cur = p
		case:
			return nil, fmt.tprintf("unknown path command '%c'", cmd)
		}
		last = cmd
	}
	line(&out, cur, start)
	return out[:], ""
}

// An SVG elliptical arc from `a` to `b` as a segment by its center (the SVG
// implementation notes' endpoint to center conversion), a line when a
// radius is 0.
@(private)
arc :: proc(out: ^[dynamic]Path_Seg, a, b: [2]f32, rx_in, ry_in, rotation: f32, large, sweep: bool) {
	if a == b do return
	if rx_in == 0 || ry_in == 0 {
		append(out, Path_Seg{kind = .Line, p = {a, b, {}, {}}})
		return
	}
	// In f64: the squares and products of coordinates up to MAX_LENGTH
	// overflow f32.
	phi := f64(rotation) * math.PI / 180
	cs, sn := math.cos(phi), math.sin(phi)
	h := [2]f64{f64(a.x - b.x) / 2, f64(a.y - b.y) / 2}
	x1 := cs * h.x + sn * h.y
	y1 := -sn * h.x + cs * h.y
	rx, ry := f64(rx_in), f64(ry_in)
	lambda := (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
	if lambda > 1 {
		rx *= math.sqrt(lambda)
		ry *= math.sqrt(lambda)
	}
	// The center offset's scale: sqrt(1 / lambda - 1) for the radii as scaled
	// (0 when they were just grown to fit).
	k := 0.0
	if lam := (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry); lam > 0 do k = math.sqrt(max(0, 1 / lam - 1))
	if large == sweep do k = -k
	cx1, cy1 := k * rx * y1 / ry, -k * ry * x1 / rx
	m := [2]f64{f64(a.x + b.x) / 2, f64(a.y + b.y) / 2}
	c := [2]f64{cs * cx1 - sn * cy1 + m.x, sn * cx1 + cs * cy1 + m.y}
	angle :: proc(u, v: [2]f64) -> f64 {
		return math.atan2(u.x * v.y - u.y * v.x, u.x * v.x + u.y * v.y)
	}
	u := [2]f64{(x1 - cx1) / rx, (y1 - cy1) / ry}
	w := [2]f64{(-x1 - cx1) / rx, (-y1 - cy1) / ry}
	t0 := angle({1, 0}, u)
	dt := angle(u, w)
	if !sweep && dt > 0 do dt -= 2 * math.PI
	if sweep && dt < 0 do dt += 2 * math.PI
	append(out, Path_Seg{kind = .Arc, p = {a, b, {f32(c.x), f32(c.y)}, {f32(rx), f32(ry)}}, arc = {f32(phi), f32(t0), f32(dt)}})
}

// The edges (x0, y0, x1, y1) of `path` moved by `at`, its curves as lines
// straying at most `tol` from them (in the path's units: PATH_TOLERANCE
// over the device px a unit spans where it is drawn), temp-allocated. The
// same edges go to both renderers.
@(private)
flatten_path :: proc(path: []Path_Seg, at: [2]f32, tolerance: f32) -> [][4]f32 {
	out := make([dynamic][4]f32, 0, len(path), context.temp_allocator)
	line :: proc(out: ^[dynamic][4]f32, a, b: [2]f32) {
		if a != b do append(out, [4]f32{a.x, a.y, b.x, b.y})
	}
	tol := tolerance if tolerance > 0 else PATH_TOLERANCE
	for s in path {
		a := s.p[0]
		switch s.kind {
		case .Line:
			line(&out, a + at, s.p[1] + at)
		case .Cubic:
			// Wang's formula: n lines keep within tol of a cubic whose
			// second differences are at most d long when n² >= 3d / (4 tol).
			p0, p1, p2, p3 := s.p[0], s.p[1], s.p[2], s.p[3]
			d1, d2 := p0 - 2 * p1 + p2, p1 - 2 * p2 + p3
			d := math.sqrt(max(d1.x * d1.x + d1.y * d1.y, d2.x * d2.x + d2.y * d2.y))
			n := lines_for(math.sqrt(0.75 * d / tol))
			prev := p0
			for k in 1 ..= n {
				t := f32(k) / f32(n)
				u := 1 - t
				p := u * u * u * p0 + 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t * p3 if k < n else p3
				line(&out, prev + at, p + at)
				prev = p
			}
		case .Arc:
			// A chord of a turn of h strays r·(1 − cos(h / 2)) from a circle
			// of radius r: the larger radius bounds an ellipse's.
			b, c, rad := s.p[1], s.p[2], s.p[3]
			r := max(rad.x, rad.y)
			dt := f64(s.arc[2])
			step := 2 * math.acos(f64(max(1 - tol / r, -1)))
			n := lines_for(f32(abs(dt) / step) if step > 0 else 1)
			cs, sn := math.cos(f64(s.arc[0])), math.sin(f64(s.arc[0]))
			prev := a
			for k in 1 ..= n {
				t := f64(s.arc[1]) + dt * f64(k) / f64(n)
				ex, ey := f64(rad.x) * math.cos(t), f64(rad.y) * math.sin(t)
				p := [2]f32{f32(cs * ex - sn * ey + f64(c.x)), f32(sn * ex + cs * ey + f64(c.y))} if k < n else b
				line(&out, prev + at, p + at)
				prev = p
			}
		}
	}
	return out[:]
}

// The lines for a curve that needs `x` of them: at least 1, at most
// PATH_MAX_LINES (NaN: the most).
@(private)
lines_for :: proc(x: f32) -> int {
	if !(x < PATH_MAX_LINES) do return PATH_MAX_LINES
	return max(1, int(math.ceil(x)))
}

// Node `i`'s clip shape in its layout space (logical px): a rounded rect,
// or edges (temp-allocated), a path's curves within `tol` logical px.
@(private)
clip_geometry :: proc(ui: ^UI, i: u32, tol: f32) -> (r: Rect, radii: raster.Radii, edges: [][4]f32, evenodd: bool) {
	s := &ui.nodes[i].style
	sh := &ui.clip_shapes[s.clip_path - 1]
	box, box_radii := bg_box(ui, ui.nodes[i].rect, s, ui.nodes[i].edges, sh.box)
	fs := s.font_size
	// `round` percentages: of the reference box (as Chromium); overlapping
	// radii scale down to fit `r`.
	corners :: proc(ui: ^UI, sh: ^Clip_Shape, fs: f32, box, r: Rect) -> raster.Radii {
		out: raster.Radii
		for c, k in sh.radius do out[k] = {bg_px(ui, c[0], fs, box.w), bg_px(ui, c[1], fs, box.h)}
		return raster.clamp_radii(out, r.w, r.h)
	}
	switch sh.kind {
	case .Box:
		return box, box_radii, nil, false
	case .Inset:
		t, rt := bg_px(ui, sh.v[0], fs, box.h), bg_px(ui, sh.v[1], fs, box.w)
		b, l := bg_px(ui, sh.v[2], fs, box.h), bg_px(ui, sh.v[3], fs, box.w)
		r = Rect{box.x + l, box.y + t, max(0, box.w - l - rt), max(0, box.h - t - b)}
		return r, corners(ui, sh, fs, box, r), nil, false
	case .Rect:
		t := bg_px(ui, sh.v[0], fs, box.h) if sh.v[0].unit != .Auto else 0
		rt := bg_px(ui, sh.v[1], fs, box.w) if sh.v[1].unit != .Auto else box.w
		b := bg_px(ui, sh.v[2], fs, box.h) if sh.v[2].unit != .Auto else box.h
		l := bg_px(ui, sh.v[3], fs, box.w) if sh.v[3].unit != .Auto else 0
		r = Rect{box.x + l, box.y + t, max(0, rt - l), max(0, b - t)}
		return r, corners(ui, sh, fs, box, r), nil, false
	case .Xywh:
		r = Rect{box.x + bg_px(ui, sh.v[0], fs, box.w), box.y + bg_px(ui, sh.v[1], fs, box.h), bg_px(ui, sh.v[2], fs, box.w), bg_px(ui, sh.v[3], fs, box.h)}
		return r, corners(ui, sh, fs, box, r), nil, false
	case .Circle, .Ellipse:
		c := [2]f32{
			box.x + box.w * sh.at[0].pct / 100 + bg_px(ui, sh.at[0].len, fs, box.w),
			box.y + box.h * sh.at[1].pct / 100 + bg_px(ui, sh.at[1].len, fs, box.h),
		}
		// Distances to the sides' lines (the center may be outside the box).
		dx := [2]f32{abs(c.x - box.x), abs(box.x + box.w - c.x)}
		dy := [2]f32{abs(c.y - box.y), abs(box.y + box.h - c.y)}
		near := [2]f32{min(dx[0], dx[1]), min(dy[0], dy[1])}
		far := [2]f32{max(dx[0], dx[1]), max(dy[0], dy[1])}
		rad: [2]f32
		for axis in 0 ..< 2 {
			l := sh.v[axis]
			ref := box.w if axis == 0 else box.h
			if sh.kind == .Circle do ref = math.sqrt(box.w * box.w + box.h * box.h) / math.SQRT_TWO
			if l.unit == .Auto {
				// closest-side / farthest-side: a circle's to any side.
				if sh.kind == .Circle {
					rad[axis] = min(near.x, near.y) if l.value == 0 else max(far.x, far.y)
				} else {
					rad[axis] = near[axis] if l.value == 0 else far[axis]
				}
			} else {
				rad[axis] = bg_px(ui, l, fs, ref)
			}
		}
		r = Rect{c.x - rad.x, c.y - rad.y, 2 * rad.x, 2 * rad.y}
		return r, {rad, rad, rad, rad}, nil, false
	case .Polygon:
		n := len(sh.points)
		out := make([][4]f32, n, context.temp_allocator)
		pt :: proc(ui: ^UI, p: [2]Length, fs: f32, box: Rect) -> [2]f32 {
			return {box.x + bg_px(ui, p[0], fs, box.w), box.y + bg_px(ui, p[1], fs, box.h)}
		}
		for k in 0 ..< n {
			a, b := pt(ui, sh.points[k], fs, box), pt(ui, sh.points[(k + 1) % n], fs, box)
			out[k] = {a.x, a.y, b.x, b.y}
		}
		return {}, {}, out, sh.evenodd
	case .Path:
		return {}, {}, flatten_path(sh.path, {box.x, box.y}, tol), sh.evenodd
	}
	return
}

// The clip shape, white, into the mask (local space, physical px). A
// path's curves are flattened by the device px it spans (`scale` and the
// transform it is drawn through).
@(private)
paint_clip_path :: proc(ui: ^UI, i: u32, s: ^Style, scale: f32, out: ^[dynamic]Draw_Cmd) {
	k := scale
	if ui.paint_ps != nil do k *= raster.affine_stretch(ui.paint_ps.xf)
	r, radii, edges, evenodd := clip_geometry(ui, i, PATH_TOLERANCE / k if k > 0 else PATH_TOLERANCE)
	white := Color{255, 255, 255, 255}
	if edges == nil {
		append(out, Draw_Rect{rect = scaled(r, scale), radii = radii * scale, fill = white, opacity = 1})
		return
	}
	owned := make([][4]f32, len(edges), mem.dynamic_arena_allocator(&ui.paint_arena))
	for e, k in edges do owned[k] = e * scale
	append(out, Draw_Polygon{edges = owned, evenodd = evenodd, color = white, opacity = 1})
}

// Whether point `p` (node `i`'s layout space) is inside its clip-path.
@(private)
clip_allows :: proc(ui: ^UI, i: u32, p: [2]f32) -> bool {
	if ui.nodes[i].style.clip_path == 0 do return true
	r, radii, edges, evenodd := clip_geometry(ui, i, PATH_TOLERANCE)
	if edges == nil do return inside_rounded(r, radii, p)
	return raster.polygon_coverage(edges, evenodd, p, 1) >= 0.5
}

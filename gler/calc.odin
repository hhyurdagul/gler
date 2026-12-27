package gler

import "core:fmt"
import "core:math"
import "core:strings"
import css "css"

// CSS math functions (CSS Values 4): calc(), min(), max() and clamp(),
// nested, over numbers, lengths (px, em, rem, vw, vh, vmin, vmax, cqw,
// cqh, cqi, cqb, cqmin, cqmax),
// percentages, angles and times.
//
// An expression is type-checked as it is parsed (`1px + 2` is an error, a
// product needs a number on one side, a quotient on the right) and folded
// as far as it can be: what ends in one unit becomes the token a stylesheet
// could have held (`calc(2 * (3px + 1px))` is `8px`, `calc(100% / 4)` is
// `25%`), in `split_components`, so every property that takes the value
// takes the expression. What stays is a length-percentage that mixes units
// (`calc(100% - 20px)`, `min(50%, 30em)`, `calc(1em + 4px)`): a Length of
// unit `.Calc` holding the index of an expression in `UI.pools.calcs`.
//
// An expression is a list of nodes, a sum of terms (a Lin: a coefficient
// for each unit) with min and max of others and products by numbers.
// Computing the style (`calc_compute`) resolves em, rem, the viewport and
// the container units; what has no percentage left becomes px, a single term `a% + bpx`
// a percentage or another expression, and only a percentage-dependent
// expression stays `.Calc` in a computed style, to be resolved at layout
// against its basis (`resolve`). A computed expression is interned (equal
// ones share an index, so style comparisons stay cheap); it and the parsed
// ones are swept like the other style records (style_pool.odin) once no
// style, sheet, `var()` parse or list holds them.

// The units an expression sums: the first fourteen in stored expressions, the
// others while parsing (numbers, degrees and seconds fold away).
@(private)
Calc_Class :: enum u8 {
	Px,
	Pct,
	Em,
	Rem,
	Vw,
	Vh,
	Vmin,
	Vmax,
	Cqw,
	Cqh,
	Cqi,
	Cqb,
	Cqmin,
	Cqmax,
	Num,
	Deg,
	Sec,
}

@(private)
CALC_STORED :: 14 // Px .. Cqmax

// The most nodes an expression takes, and how deep parentheses and
// functions nest.
@(private)
CALC_NODES_MAX :: 48
@(private)
CALC_DEPTH_MAX :: 16

@(private)
Calc_Op :: enum u8 {
	Lin,   // the sum of each unit's coefficient `c` times the unit
	Add,   // a + b
	Scale, // a * k
	Min,   // min(a, b)
	Max,   // max(a, b)
}

// A node of a stored expression; its operands come before it.
@(private)
Calc_Node :: struct {
	op:   Calc_Op,
	a, b: u8,
	k:    f32,
	c:    [CALC_STORED]f32,
}

@(private)
Calc_Expr :: struct {
	nodes:  []Calc_Node, // the last one is the result
	nonneg: bool,        // a negative result is 0 (a size or a padding cannot go below it)
}

@(private)
Calc_Store :: struct {
	exprs:    [dynamic]Calc_Expr, // index 0 is unused: a Calc length always names one
	index:    map[u64]u32,        // by `calc_hash`: the first expression that hashed so
	free:     [dynamic]u32,       // swept slots
	sweep_at: int,                // expressions in use that start a sweep
}

// Expressions in use (and garbage not swept yet).
@(private)
calc_live :: #force_inline proc(s: ^Calc_Store) -> int {
	return len(s.exprs) - 1 - len(s.free)
}

@(private)
CALC_SWEEP_MIN :: 256

// The largest index a Length's float holds exactly.
@(private)
CALC_MAX_INDEX :: 1 << 24

// What an expression's units resolve against.
@(private)
Calc_Ctx :: struct {
	ref:      f32, // what 100% is
	fs:       f32, // em
	root:     f32, // rem
	viewport: [2]f32,
}

@(private)
calc_init :: proc(ui: ^UI) {
	s := &ui.pools.calcs
	s.exprs = make([dynamic]Calc_Expr, ui.allocator)
	append(&s.exprs, Calc_Expr{})
	s.index = make(map[u64]u32, ui.allocator)
	s.free = make([dynamic]u32, ui.allocator)
	s.sweep_at = CALC_SWEEP_MIN
}

@(private)
calc_destroy :: proc(ui: ^UI) {
	s := &ui.pools.calcs
	for e in s.exprs do delete(e.nodes, ui.allocator)
	delete(s.exprs)
	delete(s.index)
	delete(s.free)
	s^ = {}
}

@(private)
calc_hash :: proc(nodes: []Calc_Node, nonneg: bool) -> u64 {
	h: u64 = 0xcbf29ce484222325 ~ u64(nonneg)
	mix :: #force_inline proc(h: ^u64, v: u64) {
		h^ = (h^ ~ v) * 0x100000001b3
	}
	bits :: #force_inline proc(x: f32) -> u64 {
		return u64(transmute(u32)(x + 0)) // -0 hashes as +0
	}
	for n in nodes {
		mix(&h, u64(n.op) | u64(n.a) << 8 | u64(n.b) << 16)
		mix(&h, bits(n.k))
		for c in n.c do mix(&h, bits(c))
	}
	return h
}

@(private)
calc_same :: proc(a, b: []Calc_Node) -> bool {
	if len(a) != len(b) do return false
	for n, k in a {
		m := b[k]
		if n.op != m.op || n.a != m.a || n.b != m.b || n.k != m.k || n.c != m.c do return false
	}
	return true
}

// The index of the expression equal to `nodes` (a copy is kept), added
// when new. Returns 0 when the store is full.
@(private)
calc_intern :: proc(ui: ^UI, nodes: []Calc_Node, nonneg: bool) -> u32 {
	s := &ui.pools.calcs
	h := calc_hash(nodes, nonneg)
	indexed := true
	if k, hit := s.index[h]; hit {
		e := &s.exprs[k]
		if e.nonneg == nonneg && calc_same(e.nodes, nodes) do return k
		indexed = false // a collision: this one is not found again, only kept
	}
	e := Calc_Expr{nodes = make([]Calc_Node, len(nodes), ui.allocator), nonneg = nonneg}
	copy(e.nodes, nodes)
	idx: u32
	if n := len(s.free); n > 0 {
		idx = pop(&s.free)
		s.exprs[idx] = e
	} else {
		if len(s.exprs) >= CALC_MAX_INDEX {
			delete(e.nodes, ui.allocator)
			return 0
		}
		idx = u32(len(s.exprs))
		append(&s.exprs, e)
	}
	if indexed do s.index[h] = idx
	return idx
}

// The `.Calc` length `-l`; false when the expression would be too long, or
// the store is full.
@(private)
calc_negate :: proc(ui: ^UI, l: Length) -> (Length, bool) {
	e := ui.pools.calcs.exprs[int(l.value)]
	nodes := make([dynamic]Calc_Node, context.temp_allocator)
	append(&nodes, ..e.nodes)
	if last := &nodes[len(nodes) - 1]; last.op == .Lin {
		for &c in last.c do c = -c + 0
	} else {
		if len(nodes) == CALC_NODES_MAX do return {}, false
		append(&nodes, Calc_Node{op = .Scale, a = u8(len(nodes) - 1), k = -1})
	}
	idx := calc_intern(ui, nodes[:], false)
	return {f32(idx), .Calc}, idx != 0
}

// --- Evaluating ---

@(private)
calc_eval_nodes :: proc(nodes: []Calc_Node, nonneg: bool, ctx: Calc_Ctx) -> f32 {
	vals: [CALC_NODES_MAX]f32
	vw, vh := ctx.viewport.x, ctx.viewport.y
	// Container units are px once computed (calc_compute), and the parsed
	// values holding them are computed per element (container.odin).
	scale := [CALC_STORED]f32{1, ctx.ref / 100, ctx.fs, ctx.root, vw / 100, vh / 100, min(vw, vh) / 100, max(vw, vh) / 100, 0, 0, 0, 0, 0, 0}
	for n, k in nodes {
		switch n.op {
		case .Lin:
			sum: f32
			for c, j in n.c do if c != 0 do sum += c * scale[j]
			vals[k] = sum
		case .Add:   vals[k] = vals[n.a] + vals[n.b]
		case .Scale: vals[k] = vals[n.a] * n.k
		case .Min:   vals[k] = min(vals[n.a], vals[n.b])
		case .Max:   vals[k] = max(vals[n.a], vals[n.b])
		}
	}
	v := clamp_length(vals[len(nodes) - 1])
	return max(v, 0) if nonneg else v
}

// The value of the `.Calc` length `l` in px.
@(private)
calc_value :: proc(ui: ^UI, l: Length, ctx: Calc_Ctx) -> f32 {
	e := &ui.pools.calcs.exprs[int(l.value)]
	return calc_eval_nodes(e.nodes, e.nonneg, ctx)
}

// The value in px of the `.Calc` length `l` where 100% is `ref` (what a
// computed one has left to resolve; one not computed has no font size for its em).
@(private)
calc_px :: #force_inline proc(ui: ^UI, l: Length, ref: f32) -> f32 {
	return calc_value(ui, l, {ref = ref, root = ui.units.root_font, viewport = ui.units.viewport})
}

// A `.Calc` length with the same expression: whether it has a percentage.
@(private)
calc_has_pct :: proc(ui: ^UI, l: Length) -> bool {
	for n in ui.pools.calcs.exprs[int(l.value)].nodes do if n.op == .Lin && n.c[Calc_Class.Pct] != 0 do return true
	return false
}

// The expression as `px + pct%`, when it is one term.
@(private)
calc_linear :: proc(ui: ^UI, l: Length) -> (px, pct: f32, ok: bool) {
	e := &ui.pools.calcs.exprs[int(l.value)]
	if len(e.nodes) != 1 || e.nodes[0].op != .Lin do return
	c := e.nodes[0].c
	for v, k in c do if v != 0 && Calc_Class(k) != .Px && Calc_Class(k) != .Pct do return
	return c[Calc_Class.Px], c[Calc_Class.Pct], true
}

// A computed length of `px + pct%`: a px length, a percentage, or an
// expression.
@(private)
calc_from_linear :: proc(ui: ^UI, px, pct: f32, nonneg: bool) -> Length {
	a, b := clamp_length(px), clamp_length(pct)
	if b == 0 do return {max(a, 0) if nonneg else a, .Px}
	if a == 0 do return {max(b, 0) if nonneg else b, .Percent}
	n := Calc_Node{op = .Lin}
	n.c[Calc_Class.Px], n.c[Calc_Class.Pct] = a, b
	idx := calc_intern(ui, {n}, nonneg)
	if idx == 0 do return {a, .Px} // the store is full
	return {f32(idx), .Calc}
}

// A parsed `.Calc` length with its em, rem, viewport and container units
// resolved (`fs` is the em; a style's own font size, its parent's for
// font-size; container units: of the element `ui.units` is computing): px
// when no percentage is left, else a percentage or an expression in px
// and %.
@(private)
calc_compute :: proc(ui: ^UI, l: Length, fs: f32) -> Length {
	e := ui.pools.calcs.exprs[int(l.value)]
	nodes := make([]Calc_Node, len(e.nodes), context.temp_allocator)
	copy(nodes, e.nodes)
	u := &ui.units
	root := u.root_font
	vw, vh := u.viewport.x, u.viewport.y
	factors := [CALC_STORED]f32{1, 0, fs, root, vw / 100, vh / 100, min(vw, vh) / 100, max(vw, vh) / 100, 0, 0, 0, 0, 0, 0}
	has_pct := false
	for &n in nodes do if n.op == .Lin {
		px := n.c[Calc_Class.Px]
		for k in Calc_Class.Em ..= Calc_Class.Cqmax {
			if n.c[k] == 0 do continue
			if k >= .Cqw {
				px += cq_px(ui, n.c[k], Length_Unit(int(Length_Unit.Cqw) + int(k) - int(Calc_Class.Cqw)))
			} else {
				if k >= .Vw do u.used_viewport = true
				px += n.c[k] * factors[k]
			}
			n.c[k] = 0
		}
		n.c[Calc_Class.Px] = clamp_length(px)
		has_pct ||= n.c[Calc_Class.Pct] != 0
	}
	if !has_pct do return {calc_eval_nodes(nodes, e.nonneg, {}), .Px}
	if len(nodes) == 1 do return calc_from_linear(ui, nodes[0].c[Calc_Class.Px], nodes[0].c[Calc_Class.Pct], e.nonneg)
	idx := calc_intern(ui, nodes, e.nonneg)
	if idx == 0 do return {calc_eval_nodes(nodes, e.nonneg, {ref = 0}), .Px}
	return {f32(idx), .Calc}
}

// --- Sweeping ---

// Marks the expression `l` refers to.
@(private)
calc_mark :: #force_inline proc(marks: []bool, l: Length) {
	if l.unit == .Calc do marks[int(l.value)] = true
}

// Marks the expressions a sheet's or a `var()` parse's value holds.
@(private)
calc_mark_value :: proc(marks: []bool, v: Value) {
	#partial switch x in v {
	case Length:
		calc_mark(marks, x)
	case Length_Pair:
		for l in x do calc_mark(marks, l)
	case ^Shadow_Specs:
		for sp in x.items[:x.count] do for l in sp.lengths do calc_mark(marks, l)
	case ^Transform_List:
		calc_mark_transform(marks, x)
	case ^Object_Position:
		for o in x do calc_mark(marks, o.len)
	case ^Border_Image_Sides:
		for l in x.lengths do calc_mark(marks, l)
	case ^Filter_Specs:
		for op in x.ops[:x.count] do for l in op.lengths do calc_mark(marks, l)
	}
}

@(private)
calc_mark_transform :: proc(marks: []bool, t: ^Transform_List) {
	for op in t.ops[:t.count] do if op.kind == .Translate {
		for a in 0 ..< 2 do calc_mark(marks, {op.v[a], op.units[a]})
	}
}

// Marks the expressions sheets, `var()` parses and the lists that keep their
// parsed lengths until layout or paint hold (a swept list holds none).
@(private)
calc_mark_parsed :: proc(ui: ^UI, marks: []bool) {
	for &s in ui.sheets {
		for &r in s.rules do for &d in r.decls {
			for pv in d.values do calc_mark_value(marks, pv.value)
			for pv in d.dark do calc_mark_value(marks, pv.value)
		}
		for &k in s.keyframes do for &t in k.tracks do for pt in t.points do if pt.value != nil do calc_mark_value(marks, pt.value^)
	}
	for _, e in ui.style_index.var_parses do for pv in e.values do calc_mark_value(marks, pv.value)
	for &l in ui.bg_lists {
		for sz in l.sizes do for x in ([2]Length{sz.w, sz.h}) do calc_mark(marks, x)
		for p in l.positions do for o in p do calc_mark(marks, o.len)
		for &im in l.images {
			for x in im.radii do calc_mark(marks, x)
			for o in im.at do calc_mark(marks, o.len)
			for st in im.stops do calc_mark(marks, st.pos)
		}
	}
	for &l in ui.grid_lists {
		for t in l.tracks do for b in ([2]Breadth{t.min, t.max}) do calc_mark(marks, b.len)
		for t in l.auto_tracks do for b in ([2]Breadth{t.min, t.max}) do calc_mark(marks, b.len)
	}
	for &sh in ui.clip_shapes {
		for x in sh.v do calc_mark(marks, x)
		for c in sh.radius do for x in c do calc_mark(marks, x)
		for o in sh.at do calc_mark(marks, o.len)
		for p in sh.points do for x in p do calc_mark(marks, x)
	}
}

// Frees the expressions `marks` leaves unmarked, and rebuilds the index.
@(private)
calc_sweep :: proc(ui: ^UI, marks: []bool) {
	s := &ui.pools.calcs
	clear(&s.free)
	clear(&s.index)
	n := len(s.exprs)
	for n > 1 && !marks[n - 1] do n -= 1
	for k in n ..< len(s.exprs) do delete(s.exprs[k].nodes, ui.allocator)
	resize(&s.exprs, n)
	for k in 1 ..< n {
		e := &s.exprs[k]
		if !marks[k] {
			delete(e.nodes, ui.allocator)
			e^ = {}
			append(&s.free, u32(k))
			continue
		}
		h := calc_hash(e.nodes, e.nonneg)
		if h not_in s.index do s.index[h] = u32(k)
	}
	s.sweep_at = max(CALC_SWEEP_MIN, 2 * calc_live(s))
}

// --- Parsing ---

@(private)
is_calc_function :: #force_inline proc(name: string) -> bool {
	return name == "calc" || name == "min" || name == "max" || name == "clamp"
}

@(private)
Calc_Type :: enum u8 {
	Number,
	Length_Pct, // a length, a percentage, or a sum of both
	Angle,
	Time,
}

// A parsed operand: its type, and which of a length and a percentage a
// Length_Pct holds.
@(private)
Cx :: struct {
	type:    Calc_Type,
	node:    u8,
	len, pct: bool,
}

@(private)
Bnode :: struct {
	op:   Calc_Op,
	a, b: u8,
	k:    f64,
	c:    [len(Calc_Class)]f64,
}

// A name a calc() takes as a number: the channels of a relative color.
@(private)
Calc_Const :: struct {
	name:  string,
	value: f64,
}

@(private)
Calc_Builder :: struct {
	nodes:  [dynamic]Bnode,
	consts: []Calc_Const,
	toks:  []css.Token,
	pos:   int,
	depth: int,
	fn:    string, // the outer function, for messages
	err:   string,
}

@(private)
cx_name :: proc(x: Cx) -> string {
	switch x.type {
	case .Number: return "number"
	case .Angle:  return "angle"
	case .Time:   return "time"
	case .Length_Pct:
		if x.len && x.pct do return "length-percentage"
		return "percentage" if x.pct else "length"
	}
	return ""
}

@(private)
cb_fail :: proc(b: ^Calc_Builder, msg: string) {
	if b.err == "" do b.err = fmt.tprintf("in %s(): %s", b.fn, msg)
}

@(private)
cb_add :: proc(b: ^Calc_Builder, n: Bnode) -> u8 {
	if len(b.nodes) >= CALC_NODES_MAX {
		cb_fail(b, "the expression is too complex")
		return 0
	}
	append(&b.nodes, n)
	return u8(len(b.nodes) - 1)
}

@(private)
cb_skip_ws :: proc(b: ^Calc_Builder) -> bool {
	n := b.pos
	for b.pos < len(b.toks) && b.toks[b.pos].kind == .Whitespace do b.pos += 1
	return b.pos > n
}

// The one unit (and which) a term has: none (zero) or several are `n` 0
// or 2.
@(private)
lin_unit :: proc(a, b: ^Bnode) -> (cls: Calc_Class, ok: bool) {
	found := false
	for k in Calc_Class {
		if a.c[k] == 0 && b.c[k] == 0 do continue
		if found && k != cls do return cls, false
		cls, found = k, true
	}
	return cls, true
}

@(private)
cb_leaf :: proc(b: ^Calc_Builder, t: css.Token) -> Cx {
	n := Bnode{op = .Lin}
	x: Cx
	#partial switch t.kind {
	case .Number:
		n.c[Calc_Class.Num] = t.num
	case .Percentage:
		n.c[Calc_Class.Pct] = t.num
		x.type, x.pct = .Length_Pct, true
	case .Dimension:
		x.type = .Length_Pct
		x.len = true
		switch t.unit {
		case "px":   n.c[Calc_Class.Px] = t.num
		case "em":   n.c[Calc_Class.Em] = t.num
		case "rem":  n.c[Calc_Class.Rem] = t.num
		case "vw":   n.c[Calc_Class.Vw] = t.num
		case "vh":   n.c[Calc_Class.Vh] = t.num
		case "vmin": n.c[Calc_Class.Vmin] = t.num
		case "vmax": n.c[Calc_Class.Vmax] = t.num
		case "cqw":  n.c[Calc_Class.Cqw] = t.num
		case "cqh":  n.c[Calc_Class.Cqh] = t.num
		case "cqi":  n.c[Calc_Class.Cqi] = t.num
		case "cqb":  n.c[Calc_Class.Cqb] = t.num
		case "cqmin": n.c[Calc_Class.Cqmin] = t.num
		case "cqmax": n.c[Calc_Class.Cqmax] = t.num
		case "deg":  n.c[Calc_Class.Deg], x.type, x.len = t.num, .Angle, false
		case "grad": n.c[Calc_Class.Deg], x.type, x.len = t.num * 0.9, .Angle, false
		case "rad":  n.c[Calc_Class.Deg], x.type, x.len = t.num * 180 / math.PI, .Angle, false
		case "turn": n.c[Calc_Class.Deg], x.type, x.len = t.num * 360, .Angle, false
		case "s":    n.c[Calc_Class.Sec], x.type, x.len = t.num, .Time, false
		case "ms":   n.c[Calc_Class.Sec], x.type, x.len = t.num / 1000, .Time, false
		case:
			if px, ok := absolute_unit(t.unit); ok {
				n.c[Calc_Class.Px] = t.num * px
				break
			}
			cb_fail(b, fmt.tprintf("unsupported unit '%s' (use px, em, rem, vw, vh, vmin, vmax, cqw, cqh, cqi, cqb, cqmin, cqmax, in, cm, mm, q, pt, pc, %%, deg, rad, grad, turn, s or ms)", t.unit))
			return {}
		}
	case:
		cb_fail(b, fmt.tprintf("unexpected %s", css.token_string(t)))
		return {}
	}
	x.node = cb_add(b, n)
	return x
}

// Both operands of a sum or a min/max have one type; the result keeps what
// either holds.
@(private)
cb_unify :: proc(b: ^Calc_Builder, x, y: Cx, what: string) -> (Cx, bool) {
	if x.type != y.type {
		cb_fail(b, fmt.tprintf("cannot %s a %s and a %s", what, cx_name(x), cx_name(y)))
		return {}, false
	}
	return Cx{type = x.type, len = x.len || y.len, pct = x.pct || y.pct}, true
}

@(private)
cb_scale :: proc(b: ^Calc_Builder, x: Cx, k: f64) -> Cx {
	r := x
	n := &b.nodes[x.node]
	if n.op == .Lin {
		l := n^
		zero := true
		for &c in l.c do if c != 0 { // the units it has none of stay 0, whatever `k` is
			c *= k
			zero = false
		}
		// 0 times infinity is not a number.
		if zero do l.c[Calc_Class.Num if x.type == .Number else .Deg if x.type == .Angle else .Sec if x.type == .Time else .Px] = 0 * k
		r.node = cb_add(b, l)
		return r
	}
	r.node = cb_add(b, Bnode{op = .Scale, a = x.node, k = k})
	return r
}

@(private)
cb_sum :: proc(b: ^Calc_Builder, x, y: Cx, subtract: bool) -> Cx {
	r, ok := cb_unify(b, x, y, "subtract" if subtract else "add")
	if !ok do return {}
	y := y
	if subtract do y = cb_scale(b, y, -1)
	p, q := b.nodes[x.node], b.nodes[y.node]
	if p.op == .Lin && q.op == .Lin {
		l := Bnode{op = .Lin}
		for k in 0 ..< len(l.c) do l.c[k] = p.c[k] + q.c[k]
		r.node = cb_add(b, l)
	} else {
		r.node = cb_add(b, Bnode{op = .Add, a = x.node, b = y.node})
	}
	return r
}

// min or max of two operands: folded when both are one unit.
@(private)
cb_extreme :: proc(b: ^Calc_Builder, x, y: Cx, op: Calc_Op) -> Cx {
	r, ok := cb_unify(b, x, y, "compare")
	if !ok do return {}
	p, q := &b.nodes[x.node], &b.nodes[y.node]
	if p.op == .Lin && q.op == .Lin {
		if cls, one := lin_unit(p, q); one {
			take_x := p.c[cls] <= q.c[cls] if op == .Min else p.c[cls] >= q.c[cls]
			take_x ||= p.c[cls] != p.c[cls] // a NaN is the result, whichever side it is on
			r.node = x.node if take_x else y.node
			return r
		}
	}
	r.node = cb_add(b, Bnode{op = op, a = x.node, b = y.node})
	return r
}

// Whether a token other than an operator can start an operand.
@(private)
cb_starts_operand :: proc(t: css.Token) -> bool {
	#partial switch t.kind {
	case .Number, .Percentage, .Dimension, .Function, .Open_Paren, .Ident: return true
	}
	return false
}

@(private)
cb_operand :: proc(b: ^Calc_Builder) -> Cx {
	if b.err != "" do return {}
	cb_skip_ws(b)
	if b.pos >= len(b.toks) {
		cb_fail(b, "a value is missing")
		return {}
	}
	t := b.toks[b.pos]
	b.pos += 1
	#partial switch t.kind {
	case .Open_Paren:
		return cb_nested(b, "")
	case .Function:
		if !is_calc_function(t.text) {
			cb_fail(b, fmt.tprintf("'%s()' is not supported", t.text))
			return {}
		}
		return cb_nested(b, t.text)
	case .Ident:
		for k in b.consts do if strings.equal_fold(t.text, k.name) do return cb_leaf(b, css.Token{kind = .Number, num = k.value})
		switch {
		case strings.equal_fold(t.text, "pi"): return cb_leaf(b, css.Token{kind = .Number, num = math.PI})
		case strings.equal_fold(t.text, "e"):  return cb_leaf(b, css.Token{kind = .Number, num = math.E})
		}
		cb_fail(b, fmt.tprintf("unexpected '%s'", t.text))
		return {}
	}
	return cb_leaf(b, t)
}

// A parenthesis (`name` empty) or a function's arguments, up to and
// including the closing parenthesis.
@(private)
cb_nested :: proc(b: ^Calc_Builder, name: string) -> Cx {
	b.depth += 1
	defer b.depth -= 1
	if b.depth > CALC_DEPTH_MAX {
		cb_fail(b, "nested too deep")
		return {}
	}
	x: Cx
	switch name {
	case "min", "max":
		op := Calc_Op.Min if name == "min" else Calc_Op.Max
		for first := true; ; first = false {
			y := cb_sum_expr(b)
			if b.err != "" do return {}
			if first {
				x = y
			} else {
				x = cb_extreme(b, x, y, op)
			}
			cb_skip_ws(b)
			if b.pos < len(b.toks) && b.toks[b.pos].kind == .Comma {
				b.pos += 1
				continue
			}
			break
		}
	case "clamp":
		args: [3]Cx
		none: [3]bool
		for k in 0 ..< 3 {
			cb_skip_ws(b)
			if b.pos < len(b.toks) && b.toks[b.pos].kind == .Ident && b.toks[b.pos].text == "none" && k != 1 {
				b.pos += 1
				none[k] = true
			} else {
				args[k] = cb_sum_expr(b)
			}
			if b.err != "" do return {}
			cb_skip_ws(b)
			if k < 2 {
				if b.pos >= len(b.toks) || b.toks[b.pos].kind != .Comma {
					cb_fail(b, "clamp() takes a minimum, a value and a maximum")
					return {}
				}
				b.pos += 1
			}
		}
		x = args[1]
		// max(MIN, min(VAL, MAX)), where `none` leaves its side out.
		if !none[2] do x = cb_extreme(b, x, args[2], .Min)
		if !none[0] && b.err == "" do x = cb_extreme(b, args[0], x, .Max)
	case:
		x = cb_sum_expr(b)
	}
	if b.err != "" do return {}
	cb_skip_ws(b)
	if b.pos >= len(b.toks) || b.toks[b.pos].kind != .Close_Paren {
		if b.pos < len(b.toks) do cb_fail(b, fmt.tprintf("unexpected %s", css.token_string(b.toks[b.pos])))
		else do cb_fail(b, "unclosed parenthesis")
		return {}
	}
	b.pos += 1
	return x
}

// A product's factors: `*` and `/` by numbers.
@(private)
cb_product :: proc(b: ^Calc_Builder) -> Cx {
	x := cb_operand(b)
	for b.err == "" {
		cb_skip_ws(b)
		if b.pos >= len(b.toks) do break
		t := b.toks[b.pos]
		if t.kind != .Delim || (t.text != "*" && t.text != "/") do break
		b.pos += 1
		y := cb_operand(b)
		if b.err != "" do break
		divide := t.text == "/"
		switch {
		case divide:
			n := b.nodes[y.node]
			if y.type != .Number {
				cb_fail(b, fmt.tprintf("cannot divide by a %s (only by a number)", cx_name(y)))
				return {}
			}
			x = cb_scale(b, x, 1 / n.c[Calc_Class.Num])
		case x.type == .Number:
			x = cb_scale(b, y, b.nodes[x.node].c[Calc_Class.Num])
		case y.type == .Number:
			x = cb_scale(b, x, b.nodes[y.node].c[Calc_Class.Num])
		case:
			cb_fail(b, fmt.tprintf("cannot multiply a %s and a %s (one side must be a number)", cx_name(x), cx_name(y)))
			return {}
		}
	}
	return x
}

// A sum's terms: `+` and `-` with whitespace around them.
@(private)
cb_sum_expr :: proc(b: ^Calc_Builder) -> Cx {
	x := cb_product(b)
	for b.err == "" {
		cb_skip_ws(b)
		if b.pos >= len(b.toks) do break
		space := b.pos > 0 && b.toks[b.pos - 1].kind == .Whitespace
		t := b.toks[b.pos]
		if t.kind != .Delim || (t.text != "+" && t.text != "-") {
			if cb_starts_operand(t) do cb_fail(b, fmt.tprintf("an operator is missing before %s ('+' and '-' need whitespace around them)", css.token_string(t)))
			break
		}
		b.pos += 1
		if !space || b.pos >= len(b.toks) || b.toks[b.pos].kind != .Whitespace {
			cb_fail(b, "'+' and '-' need whitespace around them")
			return {}
		}
		y := cb_product(b)
		if b.err != "" do break
		x = cb_sum(b, x, y, t.text == "-")
	}
	return x
}

// Parses the arguments of the calc-family function `name` (without its
// closing parenthesis).
@(private)
calc_parse :: proc(b: ^Calc_Builder, name: string, args: []css.Token) -> Cx {
	b.fn = name
	// The arguments end the tokens: a parenthesis closes them, as in a nested call.
	owned := make([]css.Token, len(args) + 1, context.temp_allocator)
	copy(owned, args)
	owned[len(args)] = css.Token{kind = .Close_Paren}
	b.toks = owned
	x := cb_nested(b, name)
	if b.err == "" && b.pos < len(b.toks) do cb_fail(b, fmt.tprintf("unexpected %s", css.token_string(b.toks[b.pos])))
	// A NaN anywhere (`1px / 0 - 1px / 0`) makes the whole expression one,
	// and that is 0 (CSS Values 4).
	if b.err == "" && cb_is_nan(b, x.node) do b.nodes[x.node] = Bnode{op = .Lin}
	return x
}

@(private)
cb_is_nan :: proc(b: ^Calc_Builder, k: u8) -> bool {
	n := &b.nodes[k]
	switch n.op {
	case .Lin:
		for c in n.c do if c != c do return true
	case .Scale:
		return n.k != n.k || cb_is_nan(b, n.a)
	case .Add, .Min, .Max:
		return cb_is_nan(b, n.a) || cb_is_nan(b, n.b)
	}
	return false
}

// The token an expression folds to, when it ends in one unit.
@(private)
calc_token :: proc(b: ^Calc_Builder, x: Cx, at: css.Token) -> (t: css.Token, ok: bool) {
	n := &b.nodes[x.node]
	if n.op != .Lin do return
	cls: Calc_Class
	count := 0
	for c, k in n.c do if c != 0 {
		cls = Calc_Class(k)
		count += 1
	}
	if count > 1 do return
	if count == 0 {
		switch x.type {
		case .Number:     cls = .Num
		case .Angle:      cls = .Deg
		case .Time:       cls = .Sec
		case .Length_Pct: cls = .Pct if x.pct && !x.len else .Px
		}
	}
	t = at
	t.text = "calc" // computed from an expression: a negative value is clamped, not an error
	t.num = n.c[cls]
	t.num = clamp(t.num, -MAX_LENGTH, MAX_LENGTH)
	switch cls {
	case .Num:  t.kind = .Number
	case .Pct:  t.kind = .Percentage
	case .Px:   t.kind, t.unit = .Dimension, "px"
	case .Em:   t.kind, t.unit = .Dimension, "em"
	case .Rem:  t.kind, t.unit = .Dimension, "rem"
	case .Vw:   t.kind, t.unit = .Dimension, "vw"
	case .Vh:   t.kind, t.unit = .Dimension, "vh"
	case .Vmin: t.kind, t.unit = .Dimension, "vmin"
	case .Vmax: t.kind, t.unit = .Dimension, "vmax"
	case .Cqw, .Cqh, .Cqi, .Cqb, .Cqmin, .Cqmax:
		t.kind, t.unit = .Dimension, CQ_UNIT_NAMES[Length_Unit(int(Length_Unit.Cqw) + int(cls) - int(Calc_Class.Cqw))]
	case .Deg:  t.kind, t.unit = .Dimension, "deg"
	case .Sec:  t.kind, t.unit = .Dimension, "s"
	}
	return t, true
}

// The unit of the token an unfoldable expression becomes: no stylesheet
// holds it (a unit has no parenthesis), so only `fold_calc_tokens` makes
// one; its `num` is the expression's index.
@(private)
CALC_UNIT :: "(calc)"

// `toks` with each calc(), min(), max() and clamp() (outermost ones) replaced
// by one token: what its type-checked, folded value ends in (a number, a
// percentage, a dimension), or, for an expression that mixes units, a
// CALC_UNIT dimension holding its index in the UI's store (`parsing_ui`).
// So a property parses an expression as it parses a value, and the tokens
// that hold none are returned as they are. A relative color's arguments are
// left alone (`rgb(from ...)`: its expressions take the color's channels,
// `consts`, which the color parser knows), and `consts` name numbers in the
// expressions.
@(private)
fold_calc_tokens :: proc(toks: []css.Token, consts: []Calc_Const = nil) -> ([]css.Token, string) {
	first := -1
	for t, k in toks do if t.kind == .Function && (is_calc_function(t.text) || (is_color_function(t.text) && is_relative_color(toks[k + 1:]))) {
		first = k
		break
	}
	if first < 0 do return toks, ""
	out := make([dynamic]css.Token, 0, len(toks), context.temp_allocator)
	append(&out, ..toks[:first])
	for i := first; i < len(toks); {
		t := toks[i]
		relative := t.kind == .Function && is_color_function(t.text) && is_relative_color(toks[i + 1:])
		if t.kind != .Function || (!is_calc_function(t.text) && !relative) {
			append(&out, t)
			i += 1
			continue
		}
		depth, j := 1, i + 1
		for j < len(toks) {
			#partial switch toks[j].kind {
			case .Function, .Open_Paren: depth += 1
			case .Close_Paren:           depth -= 1
			}
			if depth == 0 do break
			j += 1
		}
		if j >= len(toks) do return nil, fmt.tprintf("unclosed '%s('", t.text)
		if relative {
			append(&out, ..toks[i:j + 1])
			i = j + 1
			continue
		}
		b := Calc_Builder {
			nodes  = make([dynamic]Bnode, context.temp_allocator),
			consts = consts,
		}
		x := calc_parse(&b, t.text, toks[i + 1:j])
		if b.err != "" do return nil, b.err
		folded, ok := calc_token(&b, x, t)
		if !ok {
			idx := calc_store(&b, x, false)
			if idx == 0 do return nil, fmt.tprintf("more than %d calc() expressions", CALC_MAX_INDEX)
			folded = t
			folded.kind, folded.unit, folded.text, folded.num = .Dimension, CALC_UNIT, "", f64(idx)
		}
		append(&out, folded)
		i = j + 1
	}
	return out[:], ""
}

// The expression of `b` rooted at `x`, stored (what the root does not
// reach is left out).
@(private)
calc_store :: proc(b: ^Calc_Builder, x: Cx, nonneg: bool) -> u32 {
	used := make([]bool, len(b.nodes), context.temp_allocator)
	used[x.node] = true
	for k := int(x.node); k >= 0; k -= 1 {
		if !used[k] do continue
		n := b.nodes[k]
		switch n.op {
		case .Lin:
		case .Scale:           used[n.a] = true
		case .Add, .Min, .Max: used[n.a], used[n.b] = true, true
		}
	}
	remap := make([]u8, len(b.nodes), context.temp_allocator)
	nodes := make([dynamic]Calc_Node, context.temp_allocator)
	for n, k in b.nodes {
		if !used[k] do continue
		remap[k] = u8(len(nodes))
		out := Calc_Node{op = n.op, a = remap[n.a], b = remap[n.b], k = f32(n.k)}
		for j in 0 ..< CALC_STORED do out.c[j] = clamp(f32(n.c[j]), -MAX_LENGTH, MAX_LENGTH) + 0
		for j in Calc_Class.Cqw ..= Calc_Class.Cqmax do if out.c[j] != 0 do parsing_ui().container_queries.units = true
		append(&nodes, out)
	}
	return calc_intern(parsing_ui(), nodes[:], nonneg)
}

// The `.Calc` length a CALC_UNIT token `t` is, for property `name` taking
// what `allow` says: a percentage only where it takes one, and a negative
// result clamped to 0 where it takes none.
@(private)
calc_length :: proc(ui: ^UI, t: css.Token, name: string, allow: Length_Allows) -> (Length, string) {
	idx := u32(t.num)
	l := Length{f32(idx), .Calc}
	if .Percent not_in allow && calc_has_pct(ui, l) do return {}, fmt.tprintf("percentages are not supported in '%s'", name)
	e := ui.pools.calcs.exprs[idx]
	if nonneg := .Negative not_in allow; nonneg != e.nonneg {
		idx = calc_intern(ui, e.nodes, nonneg)
		if idx == 0 do return {}, fmt.tprintf("more than %d calc() expressions", CALC_MAX_INDEX)
		l.value = f32(idx)
	}
	return l, ""
}

// The expression `idx` as CSS text (explain and the layout dump show it).
@(private)
calc_string :: proc(ui: ^UI, idx: int) -> string {
	e := &ui.pools.calcs.exprs[idx]
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "calc(")
	calc_write(&b, e.nodes, len(e.nodes) - 1)
	strings.write_string(&b, ")")
	return strings.to_string(b)
}

@(private)
calc_write :: proc(b: ^strings.Builder, nodes: []Calc_Node, k: int) {
	n := nodes[k]
	switch n.op {
	case .Lin:
		units := [CALC_STORED]string{"px", "%", "em", "rem", "vw", "vh", "vmin", "vmax", "cqw", "cqh", "cqi", "cqb", "cqmin", "cqmax"}
		first := true
		for c, j in n.c do if c != 0 {
			if !first do strings.write_string(b, " + " if c > 0 else " - ")
			else if c < 0 do strings.write_string(b, "-")
			fmt.sbprintf(b, "%v%s", abs(c), units[j])
			first = false
		}
		if first do strings.write_string(b, "0px")
	case .Add:
		calc_write(b, nodes, int(n.a))
		strings.write_string(b, " + ")
		calc_write(b, nodes, int(n.b))
	case .Scale:
		strings.write_string(b, "(")
		calc_write(b, nodes, int(n.a))
		fmt.sbprintf(b, ") * %v", n.k)
	case .Min, .Max:
		strings.write_string(b, "min(" if n.op == .Min else "max(")
		calc_write(b, nodes, int(n.a))
		strings.write_string(b, ", ")
		calc_write(b, nodes, int(n.b))
		strings.write_string(b, ")")
	}
}

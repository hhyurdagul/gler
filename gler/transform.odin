package gler

import "core:fmt"
import "core:math"
import "core:strings"
import css "css"
import raster "raster"

// CSS transforms, 2D: `transform` (a list of functions), the individual
// `translate`, `rotate` and `scale`, and `transform-origin`. They change how
// a box and its subtree paint and hit, not layout. A node's matrix
// (node_matrix) maps its layout box into its parent's space: about the
// origin, translate, then rotate, then scale, then the list left to right,
// as CSS composes them. Paint carries the product down the tree; hit
// testing maps the pointer back through each inverse. A transformed box is
// the containing block of its absolute and fixed descendants (CSS).

Affine :: raster.Affine
Length_Pair :: [2]Length

@(private)
TRANSFORM_3D := [?]string{"matrix3d", "translate3d", "translatez", "scale3d", "scalez", "rotate3d", "rotatex", "rotatey", "rotatez", "perspective"}

// Bounds of `r` mapped by `m`.
@(private)
xf_bounds :: #force_inline proc(m: Affine, r: Rect) -> Rect {
	return Rect(raster.affine_bounds(m, raster.Rect(r)))
}

@(private)
is_transformed :: #force_inline proc(ui: ^UI, s: ^Style) -> bool {
	if s.transform == 0 do return false
	t := style_transform(ui, s)
	return t.list.count > 0 || t.translate[0].value != 0 || t.translate[1].value != 0 || t.rotate != 0 || t.scale != {1, 1}
}

// --- Parsing ---

@(private)
parse_transform :: proc(comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	list: Transform_List
	if len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "none" {
		append(out, Prop_Value{.Transform, value_ptr(out, list)})
		return ""
	}
	for c in comps {
		if c.tok.kind != .Function do return fmt.tprintf("invalid value %s in 'transform' (expected none or transform functions)", css.token_string(c.tok))
		if int(list.count) == MAX_TRANSFORM_OPS do return fmt.tprintf("'transform' takes at most %d functions", MAX_TRANSFORM_OPS)
		op, err := parse_transform_fn(c)
		if err != "" do return err
		list.ops[list.count] = op
		list.count += 1
	}
	append(out, Prop_Value{.Transform, value_ptr(out, list)})
	return ""
}

// One function, its comma-separated arguments in `c.args`.
@(private)
parse_transform_fn :: proc(c: Component) -> (op: Transform_Op, err: string) {
	fn := c.tok.text
	name := strings.to_lower(fn, context.temp_allocator)
	for n in TRANSFORM_3D do if n == name do return {}, fmt.tprintf("'%s()' is a 3D transform; Gler supports 2D transforms only", fn)
	inner, serr := split_components(c.args)
	if serr != "" do return {}, serr
	args := make([dynamic]Component, context.temp_allocator)
	for a, k in inner {
		if (a.tok.kind == .Comma) != (k % 2 == 1) do return {}, fmt.tprintf("'%s()' takes values separated by commas", fn)
		if a.tok.kind != .Comma do append(&args, a)
	}
	if len(inner) > 0 && inner[len(inner) - 1].tok.kind == .Comma do return {}, fmt.tprintf("'%s()' ends with a comma", fn)
	n := len(args)
	arity :: proc(fn: string, n, lo, hi: int) -> string {
		if n >= lo && n <= hi do return ""
		if lo == hi do return fmt.tprintf("'%s()' takes %d value%s", fn, lo, "" if lo == 1 else "s")
		return fmt.tprintf("'%s()' takes %d or %d values", fn, lo, hi)
	}
	op.units = {.Px, .Px}
	switch name {
	case "translate", "translatex", "translatey":
		if err = arity(fn, n, 1, 2 if name == "translate" else 1); err != "" do return
		op.kind = .Translate
		for k in 0 ..< n {
			l, e := parse_length(args[k], fn, {.Percent, .Negative})
			if e != "" do return {}, e
			axis := k if name == "translate" else (0 if name == "translatex" else 1)
			op.v[axis], op.units[axis] = l.value, l.unit
		}
	case "scale", "scalex", "scaley":
		if err = arity(fn, n, 1, 2 if name == "scale" else 1); err != "" do return
		op.kind = .Scale
		op.v[0], op.v[1] = 1, 1
		for k in 0 ..< n {
			v, e := scale_number(args[k], fn)
			if e != "" do return {}, e
			switch name {
			case "scale":
				op.v[k] = v
				if n == 1 do op.v[1] = v
			case "scalex": op.v[0] = v
			case "scaley": op.v[1] = v
			}
		}
	case "rotate":
		if err = arity(fn, n, 1, 1); err != "" do return
		op.kind = .Rotate
		op.v[0], err = parse_angle(args[0], fn)
	case "skew", "skewx", "skewy":
		if err = arity(fn, n, 1, 2 if name == "skew" else 1); err != "" do return
		op.kind = .Skew
		for k in 0 ..< n {
			a, e := parse_angle(args[k], fn)
			if e != "" do return {}, e
			op.v[k if name == "skew" else (0 if name == "skewx" else 1)] = a
		}
	case "matrix":
		if err = arity(fn, n, 6, 6); err != "" do return
		op.kind = .Matrix
		for k in 0 ..< 6 {
			op.v[k], err = parse_number(args[k], fn, min(f32), max(f32))
			if err != "" do return
		}
	case:
		return {}, fmt.tprintf("unknown transform function '%s()' (expected translate, translateX, translateY, scale, scaleX, scaleY, rotate, skew, skewX, skewY or matrix)", fn)
	}
	return
}

// A scale factor: a number or a percentage.
@(private)
scale_number :: proc(c: Component, name: string) -> (f32, string) {
	if c.tok.kind == .Percentage do return clamp_length(f32(c.tok.num / 100)), ""
	return parse_number(c, name, min(f32), max(f32))
}

// `translate: none | x [y]`.
@(private)
parse_translate_prop :: proc(comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	pair := Length_Pair{{0, .Px}, {0, .Px}}
	if !(len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "none") {
		if len(comps) > 2 do return "'translate' takes one or two lengths (2D only)"
		for c, k in comps {
			l, err := parse_length(c, "translate", {.Percent, .Negative})
			if err != "" do return err
			pair[k] = l
		}
	}
	append(out, Prop_Value{.Translate, pair})
	return ""
}

// `rotate: none | <angle>`.
@(private)
parse_rotate_prop :: proc(comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	angle: f32
	if !(len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "none") {
		if len(comps) != 1 do return "'rotate' takes one angle (2D only: no axis)"
		err: string
		angle, err = parse_angle(comps[0], "rotate")
		if err != "" do return err
	}
	append(out, Prop_Value{.Rotate, angle})
	return ""
}

// `scale: none | x [y]` (numbers or percentages).
@(private)
parse_scale_prop :: proc(comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	pair := Length_Pair{{1, .Px}, {1, .Px}}
	if !(len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "none") {
		if len(comps) > 2 do return "'scale' takes one or two numbers (2D only)"
		for c, k in comps {
			v, err := scale_number(c, "scale")
			if err != "" do return err
			pair[k] = {v, .Px}
		}
		if len(comps) == 1 do pair[1] = pair[0]
	}
	append(out, Prop_Value{.Scale, pair})
	return ""
}

// `transform-origin`: one or two of left/center/right, top/center/bottom,
// lengths and percentages (x first unless keywords say otherwise).
@(private)
parse_transform_origin :: proc(comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	name :: "transform-origin"
	if len(comps) == 0 || len(comps) > 2 do return "'transform-origin' takes one or two values (2D only)"
	// axis: 0 = x only, 1 = y only, -1 = either (center, lengths).
	value :: proc(c: Component) -> (l: Length, axis: int, err: string) {
		if c.tok.kind == .Ident {
			switch c.tok.text {
			case "left":   return {0, .Percent}, 0, ""
			case "right":  return {100, .Percent}, 0, ""
			case "top":    return {0, .Percent}, 1, ""
			case "bottom": return {100, .Percent}, 1, ""
			case "center": return {50, .Percent}, -1, ""
			}
		}
		l, err = parse_length(c, name, {.Percent, .Negative})
		return l, -1, err
	}
	a, ax, err := value(comps[0])
	if err != "" do return err
	pair := Length_Pair{a, {50, .Percent}}
	if len(comps) == 1 {
		if ax == 1 do pair = {{50, .Percent}, a}
	} else {
		b, bx, berr := value(comps[1])
		if berr != "" do return berr
		is_kw := comps[0].tok.kind == .Ident && comps[1].tok.kind == .Ident
		if ax == 1 || bx == 0 {
			if !is_kw || ax == 0 || bx == 1 do return "invalid 'transform-origin': give x then y (keywords may swap)"
			a, b = b, a
		}
		pair = {a, b}
	}
	append(out, Prop_Value{.Transform_Origin, pair})
	return ""
}

// --- Matrices ---

@(private)
length_in :: #force_inline proc(ui: ^UI, l: Length, size: f32) -> f32 {
	#partial switch l.unit {
	case .Percent: return l.value * size / 100
	case .Calc:    return calc_px(ui, l, size)
	}
	return l.value
}

@(private)
rotation :: proc(deg: f32) -> Affine {
	t := deg * f32(math.PI) / 180
	c, s := math.cos(t), math.sin(t)
	return {c, s, -s, c, 0, 0}
}

// One function in physical px (`scale` px per logical px) for a box `r`.
@(private)
op_matrix :: proc(ui: ^UI, op: Transform_Op, r: Rect, scale: f32) -> Affine {
	switch op.kind {
	case .None:      return raster.IDENTITY
	case .Translate: return raster.affine_translate(length_in(ui, {op.v[0], op.units[0]}, r.w) * scale, length_in(ui, {op.v[1], op.units[1]}, r.h) * scale)
	case .Scale:     return {op.v[0], 0, 0, op.v[1], 0, 0}
	case .Rotate:    return rotation(op.v[0])
	case .Skew:      return {1, math.tan(op.v[1] * f32(math.PI) / 180), math.tan(op.v[0] * f32(math.PI) / 180), 1, 0, 0}
	case .Matrix:    return {op.v[0], op.v[1], op.v[2], op.v[3], op.v[4] * scale, op.v[5] * scale}
	}
	return raster.IDENTITY
}

// Node `i`'s transform from its layout box into its parent's space, in
// physical px at `scale`; the identity when it has none.
@(private)
node_matrix :: proc(ui: ^UI, i: u32, scale: f32) -> Affine {
	return box_matrix(ui, i, ui.nodes[i].rect, scale)
}

// node_matrix as it would be with layout box `r` (origins and percentages
// are of the box).
@(private)
box_matrix :: proc(ui: ^UI, i: u32, r: Rect, scale: f32) -> Affine {
	return style_matrix(ui, ui.nodes[i].style, r, scale)
}

// The same for a box `r` with style `s`.
@(private)
style_matrix :: proc(ui: ^UI, s: ^Style, r: Rect, scale: f32) -> Affine {
	if !is_transformed(ui, s) do return raster.IDENTITY
	t := style_transform(ui, s)
	ox := (r.x + length_in(ui, t.origin[0], r.w)) * scale
	oy := (r.y + length_in(ui, t.origin[1], r.h)) * scale
	m := raster.affine_translate(ox, oy)
	if t.translate[0].value != 0 || t.translate[1].value != 0 {
		m = raster.affine_mul(m, raster.affine_translate(length_in(ui, t.translate[0], r.w) * scale, length_in(ui, t.translate[1], r.h) * scale))
	}
	if t.rotate != 0 do m = raster.affine_mul(m, rotation(t.rotate))
	if t.scale != {1, 1} do m = raster.affine_mul(m, Affine{t.scale.x, 0, 0, t.scale.y, 0, 0})
	for op in t.list.ops[:t.list.count] do m = raster.affine_mul(m, op_matrix(ui, op, r, scale))
	return raster.affine_mul(m, raster.affine_translate(-ox, -oy))
}

// The transforms of node `i`'s ancestors (from the window down), at `scale`.
@(private)
ancestor_xf :: proc(ui: ^UI, i: u32, scale: f32) -> Affine {
	m := raster.IDENTITY
	for a := ui.nodes[i].parent; a != 0; a = ui.nodes[a].parent {
		if is_transformed(ui, ui.nodes[a].style) do m = raster.affine_mul(node_matrix(ui, a, scale), m)
	}
	return m
}

// Node `i`'s box to window coordinates: its ancestors' transforms and its own.
@(private)
full_xf :: proc(ui: ^UI, i: u32, scale: f32) -> Affine {
	return raster.affine_mul(ancestor_xf(ui, i, scale), node_matrix(ui, i, scale))
}

// Window point `pos` in node `i`'s layout space (logical px). A transform
// that flattens the box maps everything far away.
@(private)
to_local :: proc(ui: ^UI, i: u32, pos: [2]f32) -> [2]f32 {
	m := full_xf(ui, i, 1)
	if m == raster.IDENTITY do return pos
	inv, ok := raster.affine_invert(m)
	if !ok do return {-1e9, -1e9}
	return raster.affine_apply(inv, pos.x, pos.y)
}

// Point `p` of node `i`'s layout space in window coordinates.
@(private)
to_screen :: proc(ui: ^UI, i: u32, p: [2]f32) -> [2]f32 {
	m := full_xf(ui, i, 1)
	if m == raster.IDENTITY do return p
	return raster.affine_apply(m, p.x, p.y)
}

// --- Transitions ---
//
// A transform list animates function by function when both lists have the
// same functions (the shorter one padded with identity functions, so `none`
// works too); otherwise both become matrices, decomposed into translate,
// rotate, a remaining 2x2 and scale (CSS's 2D decomposition), and those
// interpolate. Lists with percentages cannot become matrices without their
// box: those jump. A translation is its px along x and y, then its
// percentages (`anim_pair`).

// Per op: 8 bits of `ops`, its kind.
@(private)
DECOMPOSED :: u64(1) << 63

// ok = false when a translation is a calc() that does not interpolate.
@(private)
transform_anim :: proc(ui: ^UI, l: ^Transform_List) -> (v: Anim_Vec, ops: u64, ok: bool) {
	for &op, k in l.ops[:l.count] {
		ops |= u64(op.kind) << u64(8 * k)
		if op.kind == .Translate {
			t := anim_pair(ui, {{op.v[0], op.units[0]}, {op.v[1], op.units[1]}}) or_return
			copy(v[6 * k:], t[:])
		} else {
			copy(v[6 * k:], op.v[:])
		}
	}
	return v, ops, true
}

@(private)
sig_count :: proc(ops: u64) -> int {
	n := 0
	for n < MAX_TRANSFORM_OPS && (ops >> u64(8 * n)) & 0xff != 0 do n += 1
	return n
}

@(private)
transform_from_anim :: proc(ui: ^UI, v: Anim_Vec, ops: u64) -> Transform_List {
	l: Transform_List
	if ops == DECOMPOSED {
		m := recompose(v)
		l.ops[0] = Transform_Op{kind = .Matrix, units = {.Px, .Px}, v = {m.a, m.b, m.c, m.d, m.e, m.f}}
		l.count = 1
		return l
	}
	n := sig_count(ops)
	for k in 0 ..< n {
		op := anim_op(ops, v, k)
		if op.kind == .Translate {
			t := pair_length(ui, {op.v[0], op.v[1], op.v[2], op.v[3]}, false)
			op.v = {t[0].value, t[1].value, 0, 0, 0, 0}
			op.units = {t[0].unit, t[1].unit}
		}
		l.ops[k] = op
	}
	l.count = u8(n)
	return l
}

// Function `k` of an animated list, its floats as they animate.
@(private)
anim_op :: proc(ops: u64, v: Anim_Vec, k: int) -> (op: Transform_Op) {
	op.kind = Transform_Kind((ops >> u64(8 * k)) & 0xff)
	op.units = {.Px, .Px}
	for &x, j in op.v do x = v[6 * k + j]
	return
}

// The identity floats of a function kind.
@(private)
identity_values :: proc(kind: Transform_Kind) -> [6]f32 {
	#partial switch kind {
	case .Scale:  return {1, 1, 0, 0, 0, 0}
	case .Matrix: return {1, 0, 0, 1, 0, 0}
	}
	return {}
}

// The list as a matrix in logical px; ok = false with percentages.
@(private)
anim_matrix :: proc(v: Anim_Vec, ops: u64) -> (m: Affine, ok: bool) {
	if ops == DECOMPOSED do return recompose(v), true
	m = raster.IDENTITY
	for k in 0 ..< sig_count(ops) {
		op := anim_op(ops, v, k)
		if op.kind == .Translate && (op.v[2] != 0 || op.v[3] != 0) do return {}, false
		m = raster.affine_mul(m, op_matrix(nil, op, {}, 1))
	}
	return m, true
}

// CSS 2D decomposition: translate x y, scale x y, angle (deg), then the
// remaining 2x2 (m11 m12 m21 m22): the matrix is `recompose`d as
// translate · rotate(angle) · remaining · scale. (m11 m12) and (m21 m22) are
// the matrix's first and second column, as in `Affine`.
@(private)
decompose :: proc(m: Affine) -> (d: Anim_Vec) {
	r0, r1 := [2]f32{m.a, m.b}, [2]f32{m.c, m.d}
	sx, sy := math.sqrt(r0.x * r0.x + r0.y * r0.y), math.sqrt(r1.x * r1.x + r1.y * r1.y)
	if r0.x * r1.y - r0.y * r1.x < 0 {
		if r0.x < r1.y do sx = -sx
		else do sy = -sy
	}
	if sx != 0 do r0 /= sx
	if sy != 0 do r1 /= sy
	// A collapsed axis has no direction of its own: complete the frame so
	// the remaining matrix stays a rotation-free unit one (instead of a zero
	// column that would square the scale while interpolating).
	switch {
	case sx == 0 && sy == 0: r0, r1 = {1, 0}, {0, 1}
	case sx == 0:            r0 = {r1.y, -r1.x}
	case sy == 0:            r1 = {-r0.y, r0.x}
	}
	angle := math.atan2(r0.y, r0.x)
	if angle != 0 {
		// Remaining = rotate(-angle) · [r0 r1] (left-multiplied: rotate comes first in `recompose`).
		cs, sn := r0.x, r0.y
		r0 = {cs * r0.x + sn * r0.y, -sn * r0.x + cs * r0.y}
		r1 = {cs * r1.x + sn * r1.y, -sn * r1.x + cs * r1.y}
	}
	d[0], d[1], d[2], d[3], d[4] = m.e, m.f, sx, sy, angle * 180 / f32(math.PI)
	d[5], d[6], d[7], d[8] = r0.x, r0.y, r1.x, r1.y
	return
}

// translate · rotate · remaining 2x2 · scale.
@(private)
recompose :: proc(d: Anim_Vec) -> Affine {
	m := raster.affine_mul(raster.affine_translate(d[0], d[1]), rotation(d[4]))
	m = raster.affine_mul(m, Affine{d[5], d[6], d[7], d[8], 0, 0})
	return raster.affine_mul(m, Affine{d[2], 0, 0, d[3], 0, 0})
}

// Two unlike transform values in a form they interpolate in: padded to the
// same functions, else decomposed (with CSS's fixes so the rotation takes
// the short way and flips cancel).
@(private)
transform_unify :: proc(a: Anim_Vec, ak: u64, b: Anim_Vec, bk: u64) -> (a2, b2: Anim_Vec, kind: u64, ok: bool) {
	if ak != DECOMPOSED && bk != DECOMPOSED {
		na, nb := sig_count(ak), sig_count(bk)
		short, long := min(na, nb), max(na, nb)
		mask := (u64(1) << u64(8 * short)) - 1 if short < 8 else ~u64(0)
		if ak & mask == bk & mask {
			a2, b2 = a, b
			longer := ak if na > nb else bk
			for k in short ..< long {
				id := identity_values(Transform_Kind((longer >> u64(8 * k)) & 0xff))
				for j in 0 ..< 6 {
					if na < nb do a2[6 * k + j] = id[j]
					else do b2[6 * k + j] = id[j]
				}
			}
			return a2, b2, longer, true
		}
	}
	ma, oka := anim_matrix(a, ak)
	mb, okb := anim_matrix(b, bk)
	if !oka || !okb do return {}, {}, 0, false
	a2 = a if ak == DECOMPOSED else decompose(ma)
	b2 = b if bk == DECOMPOSED else decompose(mb)
	if (a2[2] < 0 && b2[3] < 0) || (a2[3] < 0 && b2[2] < 0) {
		a2[2], a2[3] = -a2[2], -a2[3]
		a2[4] += 180 if a2[4] < 0 else -180
	}
	if a2[4] == 0 do a2[4] = 360
	if b2[4] == 0 do b2[4] = 360
	if abs(a2[4] - b2[4]) > 180 {
		if a2[4] > b2[4] do a2[4] -= 360
		else do b2[4] -= 360
	}
	return a2, b2, DECOMPOSED, true
}

// Whether two transform values show the same: equal lists once identity
// functions are dropped, or equal matrices.
@(private)
transform_same :: proc(a: Anim_Vec, ak: u64, b: Anim_Vec, bk: u64) -> bool {
	if ak == DECOMPOSED || bk == DECOMPOSED {
		ma, oka := anim_matrix(a, ak)
		mb, okb := anim_matrix(b, bk)
		if !oka || !okb do return false
		d := [6]f32{ma.a - mb.a, ma.b - mb.b, ma.c - mb.c, ma.d - mb.d, ma.e - mb.e, ma.f - mb.f}
		for x in d do if abs(x) > 1e-4 do return false
		return true
	}
	strip :: proc(v: Anim_Vec, ops: u64) -> (out: [MAX_TRANSFORM_OPS]Transform_Op, n: int) {
		for k in 0 ..< sig_count(ops) {
			op := anim_op(ops, v, k)
			if op.v == identity_values(op.kind) do continue
			out[n] = op
			n += 1
		}
		return
	}
	la, na := strip(a, ak)
	lb, nb := strip(b, bk)
	return na == nb && la == lb
}

package skald

import "core:math"

// Transitions and animations of the values that are lists or records:
// aspect-ratio (by the logarithm of the ratio), object-position, the
// border-image sizes, the background and mask positions and sizes (lists
// that repeat to their least common multiple), and clip-path shapes of one
// kind (inset(), rect(), xywh(), circle(), ellipse(), polygon() with the
// same number of points, path() of lines and curves with the same commands).
// Values interpolate when their structure matches (which components are
// px, % or numbers) and are discrete otherwise, as in browsers.
//
// What a transition makes of a list or a shape is a new record in the UI's
// lists, flagged `transient`: after `update`, those no style holds are
// swept (`transient_sweep`), so a running transition keeps them bounded.

@(private)
Transient_Lists :: struct {
	free:     [dynamic]u32, // swept slots, reused before the list grows
	live:     int,          // transient records in use (garbage not swept yet included)
	sweep_at: int,
}

@(private)
TRANSIENT_SWEEP_MIN :: 64

// The most layers a repeated background list takes, and a polygon's points,
// a path's segments (a unit code takes 2 bits of Anim_Kind.ops).
@(private)
ANIM_MAX_LAYERS :: 8
@(private)
ANIM_MAX_POINTS :: 16

// Frees the transient lists and shapes `bg_marks` and `clip_marks` (indexed
// by reference) leave unmarked, and rebuilds the indexes that find equal ones.
@(private)
transient_sweep :: proc(ui: ^UI, bg_marks, clip_marks: []bool) {
	t := &ui.pools.bg_transient
	clear(&t.free)
	t.live = 0
	for &l, k in ui.bg_lists do if l.transient {
		if l.sizes != nil || l.positions != nil {
			if bg_marks[k + 1] {
				t.live += 1
				continue
			}
			delete(l.sizes, ui.allocator)
			delete(l.positions, ui.allocator)
			l = Bg_List{transient = true}
		}
		append(&t.free, u32(k))
	}
	if len(t.free) > 0 || len(ui.bg_lists) > 0 {
		clear(&ui.pools.lists.bg)
		for &l, k in ui.bg_lists do if !(l.transient && l.sizes == nil && l.positions == nil) do list_note(&ui.pools.lists.bg, content_hash(&l), k, ui.allocator)
	}
	t.sweep_at = max(TRANSIENT_SWEEP_MIN, 2 * t.live)

	c := &ui.pools.clip_transient
	clear(&c.free)
	c.live = 0
	for &sh, k in ui.clip_shapes do if sh.transient {
		if sh.points != nil || sh.path != nil {
			if clip_marks[k + 1] {
				c.live += 1
				continue
			}
			delete(sh.points, ui.allocator)
			delete(sh.path, ui.allocator)
			sh = Clip_Shape{transient = true}
		}
		append(&c.free, u32(k))
	}
	if len(ui.clip_shapes) > 0 {
		clear(&ui.pools.lists.clip)
		for &sh, k in ui.clip_shapes do if !(sh.transient && sh.points == nil && sh.path == nil) do list_note(&ui.pools.lists.clip, content_hash(&sh), k, ui.allocator)
	}
	c.sweep_at = max(TRANSIENT_SWEEP_MIN, 2 * c.live)
}

// A transient list holding `list`'s slices (copied).
@(private)
bg_transient_list :: proc(ui: ^UI, list: Bg_List) -> Bg_Ref {
	l := list
	l.transient = true
	return new_bg_list(ui, l)
}

// --- Lengths as unit codes ---

// A px or % length as its number and a code (0 px, 1 %); an auto one is 0px.
@(private)
unit_code :: proc(l: Length) -> (code: u64, ok: bool) {
	#partial switch l.unit {
	case .Px, .Auto: return 0, true
	case .Percent:   return 1, true
	}
	return 0, false
}

@(private)
code_unit :: #force_inline proc(code: u64) -> Length_Unit {
	return .Percent if code == 1 else .Px
}

// The longhands this file animates.
@(private)
anim_lists_prop :: proc(p: Prop) -> bool {
	#partial switch p {
	case .Background_Position, .Background_Size, .Mask_Position, .Mask_Size: return true
	}
	return false
}

// Floats a list's item takes: a position four (pct, px per axis), a size two.
@(private)
list_stride :: #force_inline proc(p: Prop) -> int {
	return 4 if p == .Background_Position || p == .Mask_Position else 2
}

// Two layer lists repeat to their least common multiple of layers, so
// they match item by item (CSS "repeatable list"); more than
// ANIM_MAX_LAYERS stay unlike.
@(private)
repeat_lists :: proc(p: Prop, a: ^Anim_Vec, ak: ^Anim_Kind, b: ^Anim_Vec, bk: ^Anim_Kind) {
	na, nb := int(ak.shape & 0xff), int(bk.shape & 0xff)
	if na == 0 || nb == 0 || na == nb do return
	g, h := na, nb
	for h != 0 do g, h = h, g % h
	total := na / g * nb
	if total > ANIM_MAX_LAYERS do return
	stride := list_stride(p)
	nibbles := 0 if p == .Background_Position || p == .Mask_Position else 2 // unit codes per item (a size's two axes)
	repeat :: proc(v: ^Anim_Vec, k: ^Anim_Kind, n, total, stride, nibbles: int) {
		src := v^
		ops := k.ops
		for item in n ..< total {
			from := item % n
			for j in 0 ..< stride do v[item * stride + j] = src[from * stride + j]
			for j in 0 ..< nibbles {
				code := (ops >> u64(4 * (from * nibbles + j))) & 15
				k.ops |= code << u64(4 * (item * nibbles + j))
			}
		}
		k.shape = u16(total)
	}
	repeat(a, ak, na, total, stride, nibbles)
	repeat(b, bk, nb, total, stride, nibbles)
}

// Two clip-path shapes of one structure that differ in the units of some
// lengths: a zero in px takes the other's unit (`0` and `10%` interpolate as
// `0%` and `10%` do); other mixes of px and % stay unlike.
@(private)
unify_clip_units :: proc(ak: ^Anim_Kind, a: ^Anim_Vec, bk: ^Anim_Kind, b: ^Anim_Vec) {
	if p_shape(ak) != p_shape(bk) || ak.ops == bk.ops do return
	for slot in 0 ..< 32 {
		ca, cb := (ak.ops >> u64(2 * slot)) & 3, (bk.ops >> u64(2 * slot)) & 3
		if ca == cb do continue
		if ca == 0 && a[slot] == 0 do ak.ops |= cb << u64(2 * slot)
		else if cb == 0 && b[slot] == 0 do bk.ops |= ca << u64(2 * slot)
	}
}

@(private)
p_shape :: #force_inline proc(k: ^Anim_Kind) -> u16 {
	return k.shape
}

@(private)
anim_get_more :: proc(ui: ^UI, s: ^Style, p: Prop) -> (v: Anim_Vec, kind: Anim_Kind, ok, handled: bool) {
	handled = true
	#partial switch p {
	case .Aspect_Ratio:
		// By the logarithm of the ratio; `auto` must match (auto alone has no ratio).
		if s.aspect_ratio > 0 {
			v[0] = math.ln(s.aspect_ratio)
			kind.shape = 1 if s.aspect_auto else 0
			ok = true
		}
		return
	case .Object_Position:
		pos := ui.pools.positions.items[s.object_position]
		for a in 0 ..< 2 {
			if pos[a].len.unit != .Px && pos[a].len.unit != .Auto do return
			v[2 * a], v[2 * a + 1] = pos[a].pct, pos[a].len.value
		}
		ok = true
		return
	case .Border_Image_Slice, .Border_Image_Width, .Border_Image_Outset:
		b := style_border_image(ui, s)
		sides := b.slice if p == .Border_Image_Slice else b.width if p == .Border_Image_Width else b.outset
		for k in 0 ..< 4 {
			l := sides.lengths[k]
			code: u16
			switch {
			case sides.number[k]:      code = 2
			case l.unit == .Auto:      code = 3
			case l.unit == .Px:        code = 0
			case l.unit == .Percent:   code = 1
			case:                      return
			}
			v[k] = l.value
			kind.shape |= code << u16(2 * k)
		}
		if sides.fill do kind.shape |= 1 << 8
		ok = true
		return
	case .Background_Position, .Mask_Position:
		list := bg_positions(ui, s.bg_position if p == .Background_Position else s.mask_position)
		if len(list) > ANIM_MAX_LAYERS do return
		for item, k in list do for a in 0 ..< 2 {
			if item[a].len.unit != .Px && item[a].len.unit != .Auto do return
			v[4 * k + 2 * a], v[4 * k + 2 * a + 1] = item[a].pct, item[a].len.value
		}
		kind.shape = u16(len(list))
		ok = true
		return
	case .Background_Size, .Mask_Size:
		list := bg_sizes(ui, s.bg_size if p == .Background_Size else s.mask_size)
		if len(list) > ANIM_MAX_LAYERS do return
		for item, k in list {
			if item.kind != .Lengths do return
			for a in 0 ..< 2 {
				l := item.w if a == 0 else item.h
				code: u64
				#partial switch l.unit {
				case .Auto:    code = 0
				case .Px:      code = 1
				case .Percent: code = 2
				case:          return
				}
				v[2 * k + a] = l.value
				kind.ops |= code << u64(4 * (2 * k + a))
			}
		}
		kind.shape = u16(len(list))
		ok = true
		return
	case .Clip_Path:
		v, kind, ok = clip_anim_get(ui, s.clip_path)
		return
	}
	return {}, {}, false, false
}

@(private)
anim_set_more :: proc(ui: ^UI, s: ^Style, p: Prop, v: Anim_Vec, kind: Anim_Kind) -> bool {
	#partial switch p {
	case .Aspect_Ratio:
		s.aspect_ratio, s.aspect_auto = math.exp(v[0]), kind.shape & 1 != 0
	case .Object_Position:
		off :: proc(v: Anim_Vec, a: int) -> Bg_Offset {
			return {v[2 * a], {v[2 * a + 1], .Px}}
		}
		s.object_position = intern_position(ui, {off(v, 0), off(v, 1)})
	case .Border_Image_Slice, .Border_Image_Width, .Border_Image_Outset:
		b := style_border_image(ui, s)^
		sides := &b.slice if p == .Border_Image_Slice else &b.width if p == .Border_Image_Width else &b.outset
		for k in 0 ..< 4 {
			code := (kind.shape >> u16(2 * k)) & 3
			value := max(v[k], 0)
			sides.number[k] = code == 2
			switch code {
			case 0, 2: sides.lengths[k] = {value, .Px}
			case 1:    sides.lengths[k] = {value, .Percent}
			case:      sides.lengths[k] = {}
			}
		}
		sides.fill = kind.shape & (1 << 8) != 0
		s.border_image_sizes = intern_border_image(ui, b)
	case .Background_Position, .Mask_Position:
		n := int(kind.shape & 0xff)
		items := make([][2]Bg_Offset, n, context.temp_allocator)
		for k in 0 ..< n do for a in 0 ..< 2 do items[k][a] = {v[4 * k + 2 * a], {v[4 * k + 2 * a + 1], .Px}}
		ref := bg_transient_list(ui, {positions = items})
		if p == .Background_Position do s.bg_position = ref
		else do s.mask_position = ref
	case .Background_Size, .Mask_Size:
		n := int(kind.shape & 0xff)
		items := make([]Bg_Size, n, context.temp_allocator)
		for k in 0 ..< n {
			for a in 0 ..< 2 {
				code := (kind.ops >> u64(4 * (2 * k + a))) & 15
				l := Length{max(v[2 * k + a], 0), .Px if code == 1 else .Percent} if code != 0 else Length{}
				if a == 0 do items[k].w = l
				else do items[k].h = l
			}
		}
		ref := bg_transient_list(ui, {sizes = items})
		if p == .Background_Size do s.bg_size = ref
		else do s.mask_size = ref
	case .Clip_Path:
		s.clip_path = clip_anim_set(ui, v, kind)
	case:
		return false
	}
	return true
}

// --- clip-path ---

// Shape bits of Anim_Kind.shape: the kind, the reference box, evenodd, and
// from bit 8 the number of points or segments.
@(private)
clip_anim_get :: proc(ui: ^UI, ref: Clip_Ref) -> (v: Anim_Vec, kind: Anim_Kind, ok: bool) {
	if ref == 0 do return
	sh := &ui.clip_shapes[ref - 1]
	kind.shape = u16(sh.kind) | u16(sh.box) << 3
	if sh.evenodd do kind.shape |= 1 << 6
	n := 0 // floats written
	bits := 0 // unit codes written
	put :: proc(v: ^Anim_Vec, kind: ^Anim_Kind, n, bits: ^int, l: Length) -> bool {
		code, ok := unit_code(l)
		if !ok || n^ >= len(v) || bits^ >= 32 do return false
		v[n^] = l.value
		kind.ops |= code << u64(2 * bits^)
		n^ += 1
		bits^ += 1
		return true
	}
	offset :: proc(v: ^Anim_Vec, kind: ^Anim_Kind, n, bits: ^int, o: Bg_Offset) -> bool {
		if o.len.unit != .Px && o.len.unit != .Auto do return false
		if n^ + 2 > len(v) do return false
		v[n^], v[n^ + 1] = o.pct, o.len.value
		n^ += 2
		return true
	}
	switch sh.kind {
	case .Box, .Path:
		if sh.kind == .Box do return
		if len(sh.path) == 0 || len(sh.path) > ANIM_MAX_POINTS do return
		for seg, k in sh.path {
			if seg.kind == .Arc do return // endpoint and center forms do not interpolate alike
			if seg.kind == .Cubic do kind.ops |= 1 << u64(2 * k)
			for j in 0 ..< 4 do for a in 0 ..< 2 do v[8 * k + 2 * j + a] = seg.p[j][a]
		}
		kind.shape |= u16(len(sh.path)) << 8
		return v, kind, true
	case .Inset, .Rect, .Xywh:
		for l in sh.v do if !put(&v, &kind, &n, &bits, l) do return {}, {}, false
		for corner in sh.radius do for l in corner do if !put(&v, &kind, &n, &bits, l) do return {}, {}, false
	case .Circle:
		if !put(&v, &kind, &n, &bits, sh.v[0]) || sh.v[0].unit == .Auto do return {}, {}, false
		for o in sh.at do if !offset(&v, &kind, &n, &bits, o) do return {}, {}, false
	case .Ellipse:
		for k in 0 ..< 2 do if !put(&v, &kind, &n, &bits, sh.v[k]) || sh.v[k].unit == .Auto do return {}, {}, false
		for o in sh.at do if !offset(&v, &kind, &n, &bits, o) do return {}, {}, false
	case .Polygon:
		if len(sh.points) == 0 || len(sh.points) > ANIM_MAX_POINTS do return
		for pt in sh.points do for l in pt do if !put(&v, &kind, &n, &bits, l) do return {}, {}, false
		kind.shape |= u16(len(sh.points)) << 8
	}
	return v, kind, true
}

@(private)
clip_anim_set :: proc(ui: ^UI, v: Anim_Vec, kind: Anim_Kind) -> Clip_Ref {
	sh := Clip_Shape{kind = Clip_Kind(kind.shape & 7), box = Bg_Box((kind.shape >> 3) & 7), evenodd = kind.shape & (1 << 6) != 0, transient = true}
	n, bits := 0, 0
	get :: proc(v: Anim_Vec, kind: Anim_Kind, n, bits: ^int) -> Length {
		code := (kind.ops >> u64(2 * bits^)) & 3
		l := Length{v[n^], code_unit(code)}
		n^ += 1
		bits^ += 1
		return l
	}
	offset :: proc(v: Anim_Vec, n: ^int) -> Bg_Offset {
		o := Bg_Offset{v[n^], {v[n^ + 1], .Px}}
		n^ += 2
		return o
	}
	count := int(kind.shape >> 8)
	switch sh.kind {
	case .Box:
	case .Path:
		segs := make([]Path_Seg, count, context.temp_allocator)
		for k in 0 ..< count {
			segs[k].kind = .Cubic if (kind.ops >> u64(2 * k)) & 1 != 0 else .Line
			for j in 0 ..< 4 do for a in 0 ..< 2 do segs[k].p[j][a] = v[8 * k + 2 * j + a]
		}
		sh.path = segs
	case .Inset, .Rect, .Xywh:
		for k in 0 ..< 4 do sh.v[k] = get(v, kind, &n, &bits)
		for c in 0 ..< 4 do for a in 0 ..< 2 do sh.radius[c][a] = get(v, kind, &n, &bits)
	case .Circle:
		sh.v[0] = get(v, kind, &n, &bits)
		for a in 0 ..< 2 do sh.at[a] = offset(v, &n)
	case .Ellipse:
		for k in 0 ..< 2 do sh.v[k] = get(v, kind, &n, &bits)
		for a in 0 ..< 2 do sh.at[a] = offset(v, &n)
	case .Polygon:
		pts := make([][2]Length, count, context.temp_allocator)
		for k in 0 ..< count do for a in 0 ..< 2 do pts[k][a] = get(v, kind, &n, &bits)
		sh.points = pts
	}
	return intern_clip_shape(ui, sh)
}

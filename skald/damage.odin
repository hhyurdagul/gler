package skald

import "base:runtime"
import "core:math"
import "core:mem"
import "core:slice"
import raster "raster"

// Partial redraws. The GPU keeps the frame it drew in a texture of its own
// (gpu_wgpu.odin) and, beside it, the draw list of that frame: the commands,
// the paint arena they point into, and where each can change the window's
// pixels (`Draw_Info`). The next frame's list is compared with it; the window
// px of the commands that differ, old and new, are the damage, the only part
// of the frame drawn again (over what the texture holds), from the commands
// that can reach it. The texture then goes to the screen whole.

// The most rects a frame's damage is kept in (disjoint): one more and the two
// whose union adds the least area become that union.
@(private)
MAX_DAMAGE_RECTS :: 4

// Damage covering more than this share of the window draws the whole frame:
// it costs about the same, and needs neither the culling nor the clips.
@(private)
DAMAGE_FULL_SHARE :: 0.5

// What a draw list command does beside its bytes: where it can change the
// window, the data it points to, and the clip and transform it is drawn
// through (the same command under another clip draws other pixels).
// Compositing a group works pixel by pixel but for its filters, whose reach
// spreads a change, backdrop-filters, which read their whole box
// (draw_damage), and blending as a mask, which changes all the parent drew:
// the change of a command in a group is its own px spread by that reach.
@(private)
Draw_Info :: struct {
	// Window px (whole, within the window) whose pixels the command can
	// change: what it draws, spread by the filters of the groups it is drawn
	// in. A group's start, end and mask have all it composites (a mask that
	// comes or goes changes all of it); a group blending as a mask has its
	// parent's box too. Empty for state commands and for what draws nothing
	// in the window.
	bounds:  Rect,
	box:     Rect, // a Draw_Group: window px that hold all drawn in it (its filters' reach aside), empty when nothing is
	version: u32, // an image's version (`add_image` replaces pixels in place)
	clip:    i32, // the Draw_Clip in effect (its index), -1 for none
	xf:      i32, // the Draw_Transform in effect, -1 for none (identity)
	end:     i32, // a Draw_Group: the index of its Draw_Group_End
	same:    bool, // the command at this index in the frame before draws the same, through the same clip and transform
}

// The part of the window a frame draws: all of it (`full`), or `count` rects
// (window px, whole, disjoint); none when nothing changed. Rects covering
// more than `limit` px make it all.
@(private)
Damage :: struct {
	full:  bool,
	count: int,
	rects: [MAX_DAMAGE_RECTS + 1]Rect, // one spare for the rect being merged in
	limit: f32,
}

// The frame in the GPU's frame texture, and the one being drawn. The kept
// frame's list and arena are the painter's own (UI.draw, UI.paint_arena)
// taken over when it was drawn, the painter getting the ones they replace
// to paint the next frame into: two lists and two arenas take turns, never
// copied.
@(private)
Draw_History :: struct {
	draw:       [dynamic]Draw_Cmd, // its pointers are compared, never followed but into `arena`
	arena:      mem.Dynamic_Arena, // what `draw` and `info` point to
	info:       [dynamic]Draw_Info,
	size:       [2]u32,
	scale:      f32,
	valid:      bool, // false: the texture holds nothing usable (none drawn yet, a new surface, atlases reset)
	// The frame being drawn: its commands' info and backdrop boxes, its size
	// and scale; it becomes the history once it is drawn (draw_history_keep).
	next:       [dynamic]Draw_Info,
	backdrops:  [dynamic]int, // the draw list's backdrop-filters
	next_size:  [2]u32,
	next_scale: f32,
}

@(private)
draw_history_init :: proc(h: ^Draw_History, allocator := context.allocator) {
	h.info = make([dynamic]Draw_Info, allocator)
	h.next = make([dynamic]Draw_Info, allocator)
	h.backdrops = make([dynamic]int, allocator)
}

@(private)
draw_history_destroy :: proc(h: ^Draw_History) {
	delete(h.draw)
	delete(h.info)
	delete(h.next)
	delete(h.backdrops)
	if h.arena.block_allocator.procedure != nil do mem.dynamic_arena_destroy(&h.arena)
	h^ = {}
}

// Where the frame `draw` (`size` px, at `scale`) differs from the one in the
// history, which the GPU has in its frame texture. Fills the history's next
// info, which `build_instances` culls by.
@(private)
draw_damage :: proc(h: ^Draw_History, draw: []Draw_Cmd, size: [2]u32, scale: f32) -> Damage {
	h.next_size, h.next_scale = size, scale
	d: Damage
	if !h.valid || h.size != size || h.scale != scale {
		draw_info(draw, size, &h.next, &h.backdrops)
		d.full = true
		return d
	}
	d.limit = DAMAGE_FULL_SHARE * f32(size.x) * f32(size.y)
	old, new := h.draw[:], draw
	oi := h.info[:]
	draw_info(draw, size, &h.next, &h.backdrops, old, oi)
	ni := h.next[:]
	was, now: Rect // the changes gathered so far, on each side
	if len(old) == len(new) {
		// The same number of commands (an animation, a hover, a caret): the
		// ones that differ in place.
		for &inf, k in ni do if !inf.same {
			if d.full do return d
			damage_gather(&d, &was, oi[k].bounds)
			damage_gather(&d, &now, inf.bounds)
		}
	} else {
		// Same start, same end (a command there also needs the same clip and
		// transform: one in between may have changed them).
		n := min(len(old), len(new))
		p := 0
		for p < n && ni[p].same do p += 1
		s := 0
		for s < n - p {
			i, j := len(old) - 1 - s, len(new) - 1 - s
			if oi[i].version != ni[j].version || !same_cmd(&old[i], &new[j]) || !same_state(old, &oi[i], new, &ni[j], p) do break
			s += 1
		}
		for k in p ..< len(old) - s {
			if d.full do return d
			damage_gather(&d, &was, oi[k].bounds)
		}
		for k in p ..< len(new) - s {
			if d.full do return d
			damage_gather(&d, &now, ni[k].bounds)
		}
	}
	damage_add(&d, was)
	damage_add(&d, now)
	// A backdrop-filter drawn again reads what is under its whole box: that
	// must be drawn again too (what the texture holds there is the finished
	// frame, the backdrop's own group and what is over it included), and so
	// must what its result spreads to through the filters of the groups it
	// is in (a blur around the box), not just the box.
	grew := d.count > 0
	for grew && !d.full {
		grew = false
		for at in h.backdrops do if damage_hits(&d, ni[at].bounds) && !damage_holds(&d, ni[at].bounds) {
			damage_add(&d, ni[at].bounds)
			grew = true
		}
	}
	return d
}

// The frame painted into `draw` (with `arena`) was drawn into the frame
// texture: it is the history now (its info computed by draw_damage). The
// history takes the list and the arena and gives back the ones it held (empty,
// with the same allocators, the first time), which the next frame is painted
// into.
@(private)
draw_history_keep :: proc(h: ^Draw_History, draw: ^[dynamic]Draw_Cmd, arena: ^mem.Dynamic_Arena) {
	assert(len(h.next) == len(draw^), "draw_damage was not run on this frame")
	h.draw, draw^ = draw^, h.draw
	h.arena, arena^ = arena^, h.arena
	if draw.allocator.procedure == nil do draw.allocator = h.draw.allocator
	if arena.block_allocator.procedure == nil do mem.dynamic_arena_init(arena, h.arena.block_allocator, h.arena.used_blocks.allocator)
	h.info, h.next = h.next, h.info
	h.size, h.scale, h.valid = h.next_size, h.next_scale, true
}

// The info of each command of `draw` (into `out`), and which of them are
// backdrop-filters. Groups as build_pass draws them: what is drawn grows the
// open group's box, which its filters spread and the window cuts. With the
// frame before (`old`, its info `oi`, of the same size), each command is
// compared with its (Draw_Info.same); one outside any group that draws the
// same has the same info.
@(private)
draw_info :: proc(draw: []Draw_Cmd, size: [2]u32, out: ^[dynamic]Draw_Info, backdrops: ^[dynamic]int, old: []Draw_Cmd = nil, oi: []Draw_Info = nil) {
	resize(out, len(draw))
	clear(backdrops)
	frame := Rect{0, 0, f32(size.x), f32(size.y)}
	open := make([dynamic]Open_Group_Box, context.temp_allocator)
	reach: [4]f32 // the open groups' filters' together
	clip := frame
	xf := raster.IDENTITY
	clip_at, xf_at := i32(-1), i32(-1)
	clip_same, xf_same := true, true // whether those are the ones at their index before
	for &cmd, k in draw {
		inf := &out[k]
		cmd_same := k < len(old) && same_cmd(&old[k], &cmd)
		if img, is_image := cmd.(Draw_Image); is_image && cmd_same do cmd_same = oi[k].version == img.image.version
		same := cmd_same
		if same && !(oi[k].clip == clip_at && oi[k].xf == xf_at && clip_same && xf_same) do same = same_state(old, &oi[k], draw, &{clip = clip_at, xf = xf_at}, 0)
		if same && len(open) == 0 {
			#partial switch _ in cmd {
			case Draw_Clip, Draw_Transform, Draw_Group:
			case:
				inf^ = oi[k]
				inf.same, inf.clip, inf.xf = true, clip_at, xf_at
				continue
			}
		}
		inf^ = {clip = clip_at, xf = xf_at, end = -1, same = same}
		switch &d in cmd {
		case Draw_Clip:
			c, _ := clip_of(d)
			clip = intersect(frame, Rect{c.x, c.y, c.z - c.x, c.w - c.y})
			// Ending the clip is no clip: a list that never clipped and one
			// that clipped and stopped draw alike (same_state).
			clip_at = i32(k) if d.on else -1
			clip_same = cmd_same || !d.on
			continue
		case Draw_Transform:
			xf, xf_at = d.m, i32(k) if d.m != raster.IDENTITY else -1
			xf_same = cmd_same || xf_at < 0
			continue
		case Draw_Group:
			r: [4]f32
			if d.filters != nil do r = raster.filter_reach(d.filters)
			append(&open, Open_Group_Box{at = k, mask = -1, reach = r, outer = reach, clip = clip, filtered = d.filters != nil})
			// (A blur on a smaller copy takes in a little from past its reach.)
			if d.filters != nil do reach += r + raster.filters_resample(d.filters)
			continue
		case Draw_Mask:
			open[len(open) - 1].mask = k
			continue
		case Draw_Group_End:
			g := pop(&open)
			reach = g.outer // (taking its reach off again would round the others' away when it is huge)
			b := g.box
			out[g.at].box = b
			// A blur on a smaller copy is laid out from the box's corner: one
			// whose box moved differs a little everywhere.
			if g.filtered && out[g.at].same && oi[g.at].box != b && raster.filters_resample(draw[g.at].(Draw_Group).filters) > 0 do out[g.at].same = false
			if g.filtered && b.w > 0 do b = reached(b, g.reach, g.clip) // its result is cut by the clip it began in
			if raster.is_mask_op(draw[g.at].(Draw_Group).blend) && len(open) > 0 {
				// It changes what is under it wherever its parent drew.
				parent := open[len(open) - 1].box
				if parent.w > 0 do b = parent if b.w <= 0 else union_rect(b, parent)
			}
			b = intersect(b, frame)
			grow_box(open[:], b)
			bounds := spread(b, reach, frame)
			out[g.at].bounds, out[g.at].end = bounds, i32(k)
			if g.mask >= 0 do out[g.mask].bounds = bounds
			inf.bounds = bounds
			continue
		case Draw_Backdrop:
			own := cmd_bounds(cmd, xf, clip)
			grow_box(open[:], own)
			inf.bounds = spread(own, reach, frame)
			if inf.bounds.w > 0 do append(backdrops, k)
			continue
		case Draw_Image:
			inf.version = d.image.version
		case Draw_Rect, Draw_Glyph, Draw_Shadow, Draw_Gradient, Draw_Polygon:
		}
		own := cmd_bounds(cmd, xf, clip) // within the window: so is the clip
		grow_box(open[:], own)
		inf.bounds = spread(own, reach, frame)
	}
}

// A group draw_info is in.
@(private = "file")
Open_Group_Box :: struct {
	at:    int,
	mask:  int, // its Draw_Mask, -1 for none
	box:      Rect, // what is drawn in it, window px
	reach:    [4]f32, // its filters'
	outer:    [4]f32, // the filters' of the groups around it, together
	clip:     Rect, // the clip it began in, within the window
	filtered: bool,
}

// What is drawn grows the innermost open group's box.
@(private = "file")
grow_box :: proc(open: []Open_Group_Box, r: Rect) {
	if len(open) == 0 || r.w <= 0 || r.h <= 0 do return
	top := &open[len(open) - 1]
	top.box = r if top.box.w <= 0 else union_rect(top.box, r)
}

// `r` spread by `reach` (left, top, right, bottom) and a pixel more on each
// side (anti-aliasing), within `frame` (whole px from 0), out to whole px.
@(private = "file")
spread :: proc(r: Rect, reach: [4]f32, frame: Rect) -> Rect {
	if r.w <= 0 || r.h <= 0 do return {}
	x0, y0 := max(r.x - reach[0] - 1, 0), max(r.y - reach[1] - 1, 0)
	x1, y1 := min(r.x + r.w + reach[2] + 1, frame.w), min(r.y + r.h + reach[3] + 1, frame.h)
	if x1 <= x0 || y1 <= y0 do return {}
	// Not negative: truncation floors, and ceils with one more for a fraction.
	fx0, fy0, fx1, fy1 := f32(int(x0)), f32(int(y0)), f32(int(x1)), f32(int(y1))
	if fx1 < x1 do fx1 += 1
	if fy1 < y1 do fy1 += 1
	return Rect{fx0, fy0, fx1 - fx0, fy1 - fy0}
}

// The clip build_pass applies for `d`: its rect out to whole px (NO_CLIP when
// it ends clipping), and `d` itself when it also clips by a shape.
@(private)
clip_of :: proc(d: Draw_Clip) -> ([4]f32, Draw_Clip) {
	if !d.on do return NO_CLIP, {}
	c := [4]f32{math.floor(d.rect.x), math.floor(d.rect.y), math.ceil(d.rect.x + d.rect.w), math.ceil(d.rect.y + d.rect.h)}
	return c, d if d.shaped else {}
}

// Whether two commands draw the same, but for an image's version: the same
// values (what they point to in the paint arenas compared by contents, not
// address).
@(private = "file")
same_cmd :: proc(a, b: ^Draw_Cmd) -> bool {
	// Most are glyphs: their bytes are all values but for a little padding.
	if x, is_glyph := &a.(Draw_Glyph); is_glyph {
		y := (&b.(Draw_Glyph)) or_return
		WORDS :: offset_of(Draw_Glyph, blurred) / size_of(u64)
		#assert(offset_of(Draw_Glyph, blurred) % size_of(u64) == 0)
		p, q := (^[WORDS]u64)(x), (^[WORDS]u64)(y)
		#unroll for k in 0 ..< WORDS do if p[k] != q[k] do return false
		return x.blurred == y.blurred && x.device == y.device
	}
	// The same bytes are the same values; other bytes may still be (the
	// paint arena's addresses move when an earlier command takes more or
	// less of it, -0 and +0 differ, and a struct's padding holds whatever
	// its builder left there).
	if runtime.memory_equal(a, b, size_of(Draw_Cmd)) do return true
	return same_values(a, b)
}

// Whether two commands hold the same field values.
@(private = "file")
same_values :: proc(a, b: ^Draw_Cmd) -> bool {
	switch x in a^ {
	case Draw_Rect:      y := b.(Draw_Rect) or_return; return x == y
	case Draw_Glyph:     y := b.(Draw_Glyph) or_return; return x.x == y.x && x.y == y.y && x.w == y.w && x.h == y.h && raw_data(x.alpha) == raw_data(y.alpha) && len(x.alpha) == len(y.alpha) && x.color == y.color && x.opacity == y.opacity && x.blurred == y.blurred && x.device == y.device
	case Draw_Clip:      y := b.(Draw_Clip) or_return; return same_clip(x, y)
	case Draw_Image:     y := b.(Draw_Image) or_return; return x == y
	case Draw_Shadow:    y := b.(Draw_Shadow) or_return; return x == y
	case Draw_Transform: y := b.(Draw_Transform) or_return; return x == y
	case Draw_Gradient:  y := b.(Draw_Gradient) or_return; return x.area == y.area && x.radii == y.radii && x.tile == y.tile && x.repeat == y.repeat && x.kind == y.kind && x.geom == y.geom && x.repeating == y.repeating && x.opacity == y.opacity && x.space == y.space && slice.equal(x.stops, y.stops)
	case Draw_Group:     y := b.(Draw_Group) or_return; return x.opacity == y.opacity && x.blend == y.blend && same_filters(x.filters, y.filters)
	case Draw_Group_End: _ = b.(Draw_Group_End) or_return; return true
	case Draw_Backdrop:  y := b.(Draw_Backdrop) or_return; return x.rect == y.rect && x.radii == y.radii && same_filters(x.filters, y.filters)
	case Draw_Mask:      _ = b.(Draw_Mask) or_return; return true
	case Draw_Polygon:   y := b.(Draw_Polygon) or_return; return x.evenodd == y.evenodd && x.color == y.color && x.opacity == y.opacity && slice.equal(x.edges, y.edges)
	}
	return false
}

// Whether two filter lists (either may be none) filter alike.
@(private = "file")
same_filters :: proc(a, b: ^raster.Filters) -> bool {
	if a == nil || b == nil do return a == b
	if a.count != b.count do return false
	for k in 0 ..< int(a.count) do if a.ops[k] != b.ops[k] do return false
	return true
}

// Whether two commands are drawn through the same clip and transform (the
// first `same` commands of both lists are the same).
@(private = "file")
same_state :: proc(old: []Draw_Cmd, oi: ^Draw_Info, new: []Draw_Cmd, ni: ^Draw_Info, same: int) -> bool {
	equal :: proc(old: []Draw_Cmd, i: i32, new: []Draw_Cmd, j: i32, same: int) -> bool {
		if i == j && int(i) < same do return true // none, or the same one
		if i < 0 || j < 0 do return false
		return runtime.memory_equal(&old[i], &new[j], size_of(Draw_Cmd)) || same_values(&old[i], &new[j])
	}
	return equal(old, oi.clip, new, ni.clip, same) && equal(old, oi.xf, new, ni.xf, same)
}

// Adds `r` to `gathered`, the changes one after another that lie together (a
// line's glyphs: joining them wastes next to nothing), or adds those to the
// damage and starts again from `r`: damage_add takes much longer.
@(private = "file")
damage_gather :: proc(d: ^Damage, gathered: ^Rect, r: Rect) {
	// (With all its rects taken, the damage would join them at a worse cost.)
	waste: f32 = 128 if d.count >= MAX_DAMAGE_RECTS else 16 // px
	if r.w <= 0 || r.h <= 0 do return
	if gathered.w > 0 {
		u := union_rect(gathered^, r)
		if u.w * u.h <= gathered.w * gathered.h + r.w * r.h + waste {
			gathered^ = u
			return
		}
		damage_add(d, gathered^)
	}
	gathered^ = r
}

// Adds `r` (whole px) to the damage, keeping its rects disjoint and at most
// MAX_DAMAGE_RECTS.
@(private)
damage_add :: proc(d: ^Damage, r: Rect) {
	if d.full || r.w <= 0 || r.h <= 0 || damage_holds(d, r) do return
	d.rects[d.count] = r
	d.count += 1
	for {
		// Overlapping rects become their union (draws repeated per rect
		// must not blend twice).
		merged := false
		outer: for i in 0 ..< d.count do for j in i + 1 ..< d.count {
			if !overlaps(d.rects[i], d.rects[j]) do continue
			d.rects[i] = union_rect(d.rects[i], d.rects[j])
			d.rects[j] = d.rects[d.count - 1]
			d.count -= 1
			merged = true
			break outer
		}
		if merged do continue
		if d.count <= MAX_DAMAGE_RECTS do break
		// Too many: the two whose union adds the least area.
		bi, bj, best := 0, 1, f32(math.F32_MAX)
		for i in 0 ..< d.count do for j in i + 1 ..< d.count {
			a, b := d.rects[i], d.rects[j]
			u := union_rect(a, b)
			if cost := u.w * u.h - a.w * a.h - b.w * b.h; cost < best do bi, bj, best = i, j, cost
		}
		d.rects[bi] = union_rect(d.rects[bi], d.rects[bj])
		d.rects[bj] = d.rects[d.count - 1]
		d.count -= 1
	}
	area: f32
	for q in d.rects[:d.count] do area += q.w * q.h
	if area > d.limit do d.full = true
}

@(private = "file")
overlaps :: proc(a, b: Rect) -> bool {
	return a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h
}

// Whether `r` reaches into the damage.
@(private)
damage_hits :: proc(d: ^Damage, r: Rect) -> bool {
	if d.full do return r.w > 0 && r.h > 0
	if r.w <= 0 || r.h <= 0 do return false
	for q in d.rects[:d.count] do if overlaps(q, r) do return true
	return false
}

// Whether one of the damage's rects holds all of `r`.
@(private = "file")
damage_holds :: proc(d: ^Damage, r: Rect) -> bool {
	for q in d.rects[:d.count] do if r.x >= q.x && r.y >= q.y && r.x + r.w <= q.x + q.w && r.y + r.h <= q.y + q.h do return true
	return false
}

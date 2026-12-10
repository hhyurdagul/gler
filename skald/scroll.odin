package skald

import "core:math"
import raster "raster"

// Scroll containers: nodes whose `overflow` is not `visible` clip their
// content to their padding box and offset it by `scroll`. Layout places the
// content as if unscrolled; `scroll_pass` then clamps every offset and shifts
// the content, so node rects stay in window coordinates.

// Logical px one wheel notch scrolls.
WHEEL_STEP :: 40

@(private)
clips :: #force_inline proc(ui: ^UI, i: u32) -> bool {
	o := ui.nodes[i].style.overflow
	return o[0] != .Visible || o[1] != .Visible
}

// The wheel and keyboard scroll this axis (auto/scroll; hidden only scrolls
// programmatically).
@(private)
user_scrollable :: proc(ui: ^UI, i: u32, axis: int) -> bool {
	o := ui.nodes[i].style.overflow[axis]
	return (o == .Auto || o == .Scroll) && ui.nodes[i].scroll_max[axis] > 0
}

// Border box minus borders: what a scroll container clips its content to.
@(private)
padding_box :: proc(ui: ^UI, i: u32) -> Rect {
	r := ui.nodes[i].rect
	b := ui.nodes[i].style.border_width
	return Rect{r.x + b[3], r.y + b[0], max(0, r.w - b[1] - b[3]), max(0, r.h - b[0] - b[2])}
}

// The inner radii of node `i`'s padding box (its border radius less its
// borders, as CSS clips), at `scale`.
@(private)
padding_radii :: proc(ui: ^UI, i: u32, scale: f32 = 1) -> raster.Radii {
	s := &ui.nodes[i].style
	if s.radius == {} do return {}
	lr := ui.nodes[i].rect
	r := scaled(lr, scale)
	return raster.box_geometry(raster.Box{rect = raster.Rect(r), radii = box_radii(s, lr.w, lr.h) * scale, border = s.border_width * scale}).inner_radii
}

// Whether `p` is inside the rounded rect `r` (corner radii clamped as CSS).
@(private)
inside_rounded :: proc(r: Rect, radii: raster.Radii, p: [2]f32) -> bool {
	if p.x < r.x || p.y < r.y || p.x >= r.x + r.w || p.y >= r.y + r.h do return false
	rad := raster.clamp_radii(radii, r.w, r.h)
	corners := [4][2]f32{{r.x + rad[0].x, r.y + rad[0].y}, {r.x + r.w - rad[1].x, r.y + rad[1].y}, {r.x + r.w - rad[2].x, r.y + r.h - rad[2].y}, {r.x + rad[3].x, r.y + r.h - rad[3].y}}
	for c, k in corners {
		dx := p.x - c.x if (k == 1 || k == 2) else c.x - p.x
		dy := p.y - c.y if (k == 2 || k == 3) else c.y - p.y
		if dx > 0 && dy > 0 && rad[k].x > 0 && rad[k].y > 0 {
			u, v := dx / rad[k].x, dy / rad[k].y
			if u * u + v * v > 1 do return false
		}
	}
	return true
}

@(private)
intersect :: proc(a, b: Rect) -> Rect {
	x0, y0 := max(a.x, b.x), max(a.y, b.y)
	x1, y1 := min(a.x + a.w, b.x + b.w), min(a.y + a.h, b.y + b.h)
	return Rect{x0, y0, max(0, x1 - x0), max(0, y1 - y0)}
}

// The smallest rect holding both.
@(private)
union_rect :: proc(a, b: Rect) -> Rect {
	x0, y0 := min(a.x, b.x), min(a.y, b.y)
	x1, y1 := max(a.x + a.w, b.x + b.w), max(a.y + a.h, b.y + b.h)
	return Rect{x0, y0, x1 - x0, y1 - y0}
}

// The part of node `i` that can be seen: its rect cut by every clipping
// ancestor in its clip chain (see clip_parent) and the window. Zero size when
// scrolled out of view.
@(private)
visible_rect :: proc(ui: ^UI, i: u32) -> Rect {
	r := intersect(ui.nodes[i].rect, Rect{0, 0, ui.size.x, ui.size.y})
	for a := clip_parent(ui, i); a != 0; a = clip_parent(ui, a) {
		if clips(ui, a) do r = intersect(r, padding_box(ui, a))
	}
	return r
}

// How far scrolling moved node `i`: rect + this = where it would be without
// scrolling.
@(private)
ancestor_scroll :: proc(ui: ^UI, i: u32) -> [2]f32 {
	return ui.nodes[i].scrolled
}

// Per physical axis, which way node `i`'s scroll offset moves its content
// in the window: -1 where its writing mode starts its content at the far
// side (vertical-rl and sideways-rl blocks stack leftward, sideways-lr
// lines run upward), so the offset counts from the start of its content
// and its content overflows past the near side.
@(private)
scroll_sign :: proc(ui: ^UI, i: u32) -> [2]f32 {
	switch ui.nodes[i].style.writing_mode {
	case .Vertical_Rl, .Sideways_Rl: return {-1, 1}
	case .Sideways_Lr:               return {1, -1}
	case .Horizontal_Tb, .Vertical_Lr:
	}
	return {1, 1}
}

// After arrange: clamps each container's scroll to its content and moves the
// node by `shift`, the scroll of its clip chain: its parent's for boxes in the
// flow, its containing block's for absolute ones, none for fixed ones.
@(private)
scroll_pass :: proc(ui: ^UI, i: u32, shift: [2]f32) {
	if clips(ui, i) {
		// Extent of the content, from the unshifted child rects (boxes in the flow).
		pb := padding_box(ui, i)
		pad := ui.nodes[i].style.padding
		sign := scroll_sign(ui, i)
		near := [2]f32{pb.x + pb.w, pb.y + pb.h}
		far := [2]f32{pb.x, pb.y}
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			cs := &ui.nodes[c].style
			if cs.display == .None || out_of_flow(cs) do continue
			cr := ui.nodes[c].rect
			near.x = min(near.x, cr.x - cs.margin[3])
			near.y = min(near.y, cr.y - cs.margin[0])
			far.x = max(far.x, cr.x + cr.w + cs.margin[1])
			far.y = max(far.y, cr.y + cr.h + cs.margin[2])
		}
		if ui.nodes[i].kind == .List {
			// Exactly its rows' length along its block axis: rows past a
			// lowered count still exist until realized away and must not
			// stretch it.
			st := ui.lists[i]
			rows := f32(st.count) * st.row_height
			switch {
			case list_axis(ui, i) == 1: far.y = pb.y + pad[0] + rows
			case sign.x < 0:            near.x = pb.x + pb.w - pad[1] - rows
			case:                       far.x = pb.x + pad[3] + rows
			}
		}
		limit := [2]f32{max(0, far.x + pad[1] - (pb.x + pb.w)), max(0, far.y + pad[2] - (pb.y + pb.h))}
		if sign.x < 0 do limit.x = max(0, pb.x - (near.x - pad[3]))
		if sign.y < 0 do limit.y = max(0, pb.y - (near.y - pad[0]))
		ui.nodes[i].scroll_max = limit
		for axis in 0 ..< 2 do ui.nodes[i].scroll[axis] = clamp(ui.nodes[i].scroll[axis], 0, limit[axis])
	} else {
		ui.nodes[i].scroll = {}
		ui.nodes[i].scroll_max = {}
	}
	ui.nodes[i].rect.x -= shift.x
	ui.nodes[i].rect.y -= shift.y
	ui.nodes[i].scrolled = shift
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		// Children in the flow move with this node's scroll; positioned ones
		// with their clip chain's (already shifted: it is an ancestor).
		child := shift + ui.nodes[i].scroll * scroll_sign(ui, i)
		if out_of_flow(&ui.nodes[c].style) {
			cp := clip_parent(ui, c)
			child = ui.nodes[cp].scrolled + ui.nodes[cp].scroll * scroll_sign(ui, cp) if cp != 0 else {}
		}
		scroll_pass(ui, c, child)
	}
}

// Only scroll offsets moved (`.Scroll`): puts every box back where arrange
// left it, then shifts and culls again; measure and arrange never read
// scroll offsets.
@(private)
rescroll :: proc(ui: ^UI) {
	unscroll :: proc(ui: ^UI, i: u32) {
		ui.nodes[i].rect.x += ui.nodes[i].scrolled.x
		ui.nodes[i].rect.y += ui.nodes[i].scrolled.y
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do unscroll(ui, c)
	}
	unscroll(ui, ui.root)
	scroll_pass(ui, ui.root, {})
	ink_pass(ui, ui.root)
}

// Scrolls node `i` by `delta` (window px) on the axes the user may scroll.
// Returns true when it moved.
@(private)
scroll_by :: proc(ui: ^UI, i: u32, delta: [2]f32) -> bool {
	cancel_smooth(ui, i) // the user takes over
	moved := false
	sign := scroll_sign(ui, i)
	for axis in 0 ..< 2 {
		if delta[axis] == 0 || !user_scrollable(ui, i, axis) do continue
		next := clamp(ui.nodes[i].scroll[axis] + delta[axis] * sign[axis], 0, ui.nodes[i].scroll_max[axis])
		if next != ui.nodes[i].scroll[axis] {
			ui.nodes[i].scroll[axis] = next
			moved = true
		}
	}
	if moved do ui.dirty += {.Scroll, .Paint}
	return moved
}

// Mouse wheel (or touchpad) at window point `pos`, `delta` in logical px:
// positive y scrolls down, positive x right. The innermost scroll container
// under the pointer that can move takes it. Returns true when something
// scrolled.
pointer_wheel :: proc(ui: ^UI, pos: [2]f32, delta: [2]f32) -> bool {
	record_wheel(ui, pos, delta)
	update(ui)
	dismiss_tooltip(ui)
	for n := hit_test(ui, pos); n != 0; n = ui.nodes[n].parent {
		moved: bool
		if ui.nodes[n].kind == .Textarea {
			moved = scroll_textarea(ui, n, delta)
		} else if clips(ui, n) {
			moved = scroll_wheel(ui, n, delta)
		}
		if moved {
			update(ui)
			set_state_chain(ui, .Hover, hit_test(ui, ui.pointer)) // content moved under the pointer
			return true
		}
	}
	return false
}

// How fast a wheel scroll catches up with its target: the distance left
// shrinks by e every WHEEL_TAU_MS (95% in three).
@(private)
WHEEL_TAU_MS :: 45

// The wheel on scroll container `i`: on a running clock the delta moves a
// target the scroll eases toward each frame (smooth_scroll_tick), so the
// separate steps of a wheel or a touchpad become continuous motion and
// rapid input adds up without restarting it. On a paused clock (no window:
// command runs, tests) it scrolls at once, as scroll_by. True when the
// target moved (false at the end: the wheel goes to the next scroller).
@(private)
scroll_wheel :: proc(ui: ^UI, i: u32, delta: [2]f32) -> bool {
	if ui.clock.paused do return scroll_by(ui, i, delta)
	n := &ui.nodes[i]
	k := smooth_index(ui, i)
	following := k >= 0 && ui.smooth[k].follow
	base := ui.smooth[k].to if following else n.scroll
	target := base
	sign := scroll_sign(ui, i)
	for axis in 0 ..< 2 {
		if delta[axis] == 0 || !user_scrollable(ui, i, axis) do continue
		target[axis] = clamp(base[axis] + delta[axis] * sign[axis], 0, n.scroll_max[axis])
	}
	if target == base do return false
	now := clock_ms(ui)
	// A new follow starts a frame back: the update right after the event moves.
	m := Smooth_Scroll{node = handle(ui, i), from = n.scroll, to = target, start = now, follow = true, last = ui.smooth[k].last if following else now - frame_interval(ui)}
	if k >= 0 {
		ui.smooth[k] = m
	} else {
		if ui.smooth == nil do ui.smooth = make([dynamic]Smooth_Scroll, ui.allocator)
		append(&ui.smooth, m)
	}
	return true
}

// Scrolls a textarea's text by the wheel's `delta` (window px) along its
// block axis (across in vertical writing), within its lines. False at the
// end.
@(private)
scroll_textarea :: proc(ui: ^UI, i: u32, delta: [2]f32) -> bool {
	axis := textarea_axis(ui, i)
	d := delta[axis] * scroll_sign(ui, i)[axis]
	line_h := node_line_height(ui, i)
	limit := max(0, f32(max(ui.nodes[i].line_count, 1)) * line_h - input_content(ui, i).h)
	old := ui.nodes[i].text_scroll.y
	ui.nodes[i].text_scroll.y = clamp(old + d, 0, limit)
	if ui.nodes[i].text_scroll.y == old do return false
	ui.dirty += {.Paint}
	return true
}

// The physical axis a textarea's text scrolls along: its block axis.
@(private)
textarea_axis :: proc(ui: ^UI, i: u32) -> int {
	return 0 if vertical_text(ui, i) else 1
}

// Scrolls every clipping ancestor of `i` (innermost first) the least amount
// that brings `i` into view, as browsers do for focus and scrollIntoView.
// `programmatic` (scrollIntoView, not focus) follows each container's
// scroll-behavior. Returns true when anything scrolled (or started to).
@(private)
scroll_into_view :: proc(ui: ^UI, i: u32, programmatic := false) -> bool {
	changed := false
	pending: [2]f32 // how far smooth scrolls of inner containers will still move `i`
	for a := clip_parent(ui, i); a != 0; a = clip_parent(ui, a) {
		if !clips(ui, a) do continue
		update(ui)
		r := ui.nodes[i].rect
		pb := padding_box(ui, a)
		node := [2][2]f32{{r.x - pending.x, r.x + r.w - pending.x}, {r.y - pending.y, r.y + r.h - pending.y}}
		box := [2][2]f32{{pb.x, pb.x + pb.w}, {pb.y, pb.y + pb.h}}
		target := ui.nodes[a].scroll
		sign := scroll_sign(ui, a)
		for axis in 0 ..< 2 {
			// How far the content must move back (window px), the start
			// of the node (its far side where the content starts there)
			// kept in view.
			lo, hi := node[axis][0] - box[axis][0], node[axis][1] - box[axis][1]
			delta: f32
			if sign[axis] > 0 {
				if lo < 0 {
					delta = lo
				} else if hi > 0 {
					delta = min(hi, lo)
				}
			} else {
				if hi > 0 {
					delta = hi
				} else if lo < 0 {
					delta = max(lo, hi)
				}
			}
			target[axis] = clamp(target[axis] + delta * sign[axis], 0, ui.nodes[a].scroll_max[axis])
		}
		if programmatic {
			if scroll_programmatic(ui, a, target) do changed = true
			pending += (target - ui.nodes[a].scroll) * sign // nonzero while it is still on its way
		} else if target != ui.nodes[a].scroll {
			cancel_smooth(ui, a)
			ui.nodes[a].scroll = target
			ui.dirty += {.Scroll, .Paint}
			changed = true
		}
	}
	update(ui)
	return changed
}

// PageUp/PageDown: scroll the container around the focused node, else the one
// under the pointer, by most of its height. Returns true when it scrolled.
@(private)
scroll_page :: proc(ui: ^UI, down: bool) -> bool {
	start := ui.focused if ui.focused != 0 else hit_test(ui, ui.pointer)
	for n := start; n != 0; n = ui.nodes[n].parent {
		if !clips(ui, n) || !user_scrollable(ui, n, 1) do continue
		page := math.max(padding_box(ui, n).h * 0.9, WHEEL_STEP)
		if scroll_by(ui, n, {0, page if down else -page}) {
			update(ui)
			return true
		}
	}
	return false
}

// A programmatic scroll on its way (scroll-behavior: smooth).
Smooth_Scroll :: struct {
	node:     Node,
	from, to: [2]f32,
	start:    i64,  // clock ms
	follow:   bool, // the wheel's: `to` is a target the scroll eases toward (scroll_wheel)
	last:     i64,  // follow: clock ms of the last step
}

// Scrolls the scroll container `node` to `offset`: px from the start of its
// content on each axis (0, 0 = the top; `max` past its end clamps to it), at
// once or as its `scroll-behavior` says (`smooth`: over 300 ms of clock
// time). Returns true when it moves (or starts to). The app's own scroll:
// no event.
scroll_to :: proc(ui: ^UI, node: Node, offset: [2]f32, loc := #caller_location) -> bool {
	i := index_of(ui, node, loc)
	update(ui) // the content's extent
	return scroll_programmatic(ui, i, offset)
}

// How far the scroll container `node` is scrolled: px from the start of its
// content on each axis.
scroll_offset :: proc(ui: ^UI, node: Node, loc := #caller_location) -> [2]f32 {
	return ui.nodes[index_of(ui, node, loc)].scroll
}

// How long a smooth scroll takes, eased in and out.
@(private)
SMOOTH_SCROLL_MS :: 300

// Scrolls node `i` to `to` (clamped) as its scroll-behavior says: at once,
// or smoothly over SMOOTH_SCROLL_MS from where it is now. Returns true when
// it moves (or starts to).
@(private)
scroll_programmatic :: proc(ui: ^UI, i: u32, to: [2]f32) -> bool {
	n := &ui.nodes[i]
	target := [2]f32{clamp(to.x, 0, n.scroll_max.x), clamp(to.y, 0, n.scroll_max.y)}
	k := smooth_index(ui, i)
	if n.style.scroll_behavior == .Smooth {
		if target == (ui.smooth[k].to if k >= 0 else n.scroll) do return false
		m := Smooth_Scroll{node = handle(ui, i), from = n.scroll, to = target, start = clock_ms(ui)}
		if k >= 0 {
			ui.smooth[k] = m
		} else {
			if ui.smooth == nil do ui.smooth = make([dynamic]Smooth_Scroll, ui.allocator)
			append(&ui.smooth, m)
		}
		return true
	}
	if k >= 0 do unordered_remove(&ui.smooth, k)
	if target == n.scroll do return false
	n.scroll = target
	ui.dirty += {.Scroll, .Paint}
	return true
}

@(private)
smooth_index :: proc(ui: ^UI, i: u32) -> int {
	for &m, k in ui.smooth do if m.node.index == i && valid(ui, m.node) do return k
	return -1
}

// Stops node `i`'s smooth scroll where it is (the user scrolled it).
@(private)
cancel_smooth :: proc(ui: ^UI, i: u32) {
	if k := smooth_index(ui, i); k >= 0 do unordered_remove(&ui.smooth, k)
}

// Called by `update`: moves smooth scrolls along the clock.
@(private)
smooth_scroll_tick :: proc(ui: ^UI) {
	if len(ui.smooth) == 0 do return
	now := clock_ms(ui)
	for k := len(ui.smooth) - 1; k >= 0; k -= 1 {
		m := ui.smooth[k]
		if !valid(ui, m.node) {
			unordered_remove(&ui.smooth, k)
			continue
		}
		n := &ui.nodes[m.node.index]
		if m.follow {
			dt := f32(now - m.last)
			if dt <= 0 do continue
			to := [2]f32{clamp(m.to.x, 0, n.scroll_max.x), clamp(m.to.y, 0, n.scroll_max.y)}
			next := n.scroll + (to - n.scroll) * (1 - math.exp(-dt / WHEEL_TAU_MS))
			if abs(to.x - next.x) <= 1 && abs(to.y - next.y) <= 1 {
				next = to // arrived
				unordered_remove(&ui.smooth, k)
			} else {
				// On the device pixel grid while moving: text does not shimmer.
				px := max(ui.window.scale, 1)
				next = {math.round(next.x * px) / px, math.round(next.y * px) / px}
				ui.smooth[k].last = now
			}
			if next != n.scroll {
				n.scroll = next
				ui.dirty += {.Scroll, .Paint}
				ui.wheel_moved = true
			}
			continue
		}
		t := clamp(f32(now - m.start) / SMOOTH_SCROLL_MS, 0, 1)
		e := t * t * (3 - 2 * t)
		if next := m.from + (m.to - m.from) * e; next != n.scroll {
			n.scroll = next
			ui.dirty += {.Scroll, .Paint}
		}
		if t >= 1 do unordered_remove(&ui.smooth, k)
	}
}

// Clock ms until every smooth scroll has arrived.
@(private)
smooth_left_ms :: proc(ui: ^UI) -> i64 {
	now := clock_ms(ui)
	left: i64
	for &m in ui.smooth {
		if m.follow {
			// Until the distance left is under a pixel: TAU * ln(distance).
			n := &ui.nodes[m.node.index]
			d := max(abs(m.to.x - n.scroll.x), abs(m.to.y - n.scroll.y), 1)
			left = max(left, i64(math.ceil(WHEEL_TAU_MS * math.ln(d))) + frame_interval(ui))
		} else {
			left = max(left, m.start + SMOOTH_SCROLL_MS - now)
		}
	}
	return left
}

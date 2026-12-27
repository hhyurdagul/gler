package gler

// Overlay scrollbars for scroll containers (overflow auto or scroll) and
// textareas: a thumb drawn over the content at the right or bottom edge of
// the padding box. `overflow: scroll` shows it always; otherwise it shows
// while the box is hovered or its thumb dragged, and after that (or after the
// box last scrolled, by the wheel, keys or the app) for BAR_LINGER_MS, fading
// out over BAR_FADE_MS (fling.odin, bar_level). Pressing the thumb drags it;
// pressing the track pages toward the pointer, again every HOLD_REPEAT_MS
// after HOLD_DELAY_MS while it is held, until the thumb reaches the pointer.
// A bar can be grabbed up to SCROLLBAR_HIT px from the box's edge, so thin
// bars are not a needle to hit. CSS: `scrollbar-width: auto | thin | none`,
// `scrollbar-color: auto | THUMB TRACK`.

@(private)
SCROLLBAR_AUTO :: 8
@(private)
SCROLLBAR_THIN :: 5
@(private)
SCROLLBAR_INSET :: 2      // gap between the bar and the box's edges
@(private)
SCROLLBAR_MIN_THUMB :: 24
@(private)
SCROLLBAR_HIT :: 12 // the width (across the bar) of what a press grabs, measured from the box's edge

@(private)
Scroll_Drag :: struct {
	node: Node, // {} = no thumb is being dragged
	axis: int,
	grab: f32, // pointer offset from the thumb's start along the axis
}

// Where node `i` scrolls along `axis`: offset, limit, viewport length and the
// box its bar lives in. `has` is false when it does not scroll there (or
// never shows a bar: overflow hidden, an input). A textarea's text scrolls
// along its block axis (x in vertical writing), and along its lines where they
// do not wrap; its offset and limit count from the start of its content (see
// scroll_sign).
@(private)
scroll_state :: proc(ui: ^UI, i: u32, axis: int) -> (offset, limit, view: f32, box: Rect, has: bool) {
	n := &ui.nodes[i]
	if n.kind == .Textarea {
		c := input_content(ui, i) // logical: c.h runs along the block axis
		k := text_axis(ui, i, axis)
		limit = text_scroll_limit(ui, i, k)
		return node_ext(ui, i).text_scroll[k], limit, c.w if k == 0 else c.h, padding_box(ui, i), limit > 0
	}
	o := n.style.overflow[axis]
	if o != .Auto && o != .Scroll do return
	box = padding_box(ui, i)
	view = box.w if axis == 0 else box.h
	return n.scroll[axis], n.scroll_max[axis], view, box, n.scroll_max[axis] > 0 || o == .Scroll
}

@(private)
set_scroll_offset :: proc(ui: ^UI, i: u32, axis: int, offset: f32) {
	cancel_smooth(ui, i) // the user takes over
	_, limit, _, _, _ := scroll_state(ui, i, axis)
	v := clamp(offset, 0, limit)
	if ui.nodes[i].kind == .Textarea {
		k := text_axis(ui, i, axis)
		if v == node_ext(ui, i).text_scroll[k] do return
		set_text_scroll(ui, i, k, v)
		ui.dirty += {.Paint}
		return
	}
	if v == ui.nodes[i].scroll[axis] do return
	ui.nodes[i].scroll[axis] = v
	scroll_moved(ui, i)
}

// Track and thumb of node `i`'s bar along `axis`, when it shows one now.
@(private)
scrollbar_rects :: proc(ui: ^UI, i: u32, axis: int) -> (track, thumb: Rect, ok: bool) {
	s := ui.nodes[i].style
	if s.scrollbar_width == .None || s.display == .None do return
	offset, limit, view, box, has := scroll_state(ui, i, axis)
	if !has do return
	dragging := live(ui, ui.scroll_drag.node) == i && ui.scroll_drag.axis == axis
	if !(s.overflow[axis] == .Scroll || bar_hovered(ui, i) || dragging || bar_level(ui, i) > 0) do return

	w := f32(SCROLLBAR_THIN if s.scrollbar_width == .Thin else SCROLLBAR_AUTO)
	_, _, _, _, other := scroll_state(ui, i, 1 - axis)
	corner := w + SCROLLBAR_INSET if other else 0 // leave the corner to the other bar
	if resizable(ui, i) do corner = max(corner, RESIZER) // and to the resize grip
	if axis == 1 {
		track = {box.x + box.w - w - SCROLLBAR_INSET, box.y + SCROLLBAR_INSET, w, box.h - 2 * SCROLLBAR_INSET - corner}
	} else {
		track = {box.x + SCROLLBAR_INSET, box.y + box.h - w - SCROLLBAR_INSET, box.w - 2 * SCROLLBAR_INSET - corner, w}
	}
	length := track.h if axis == 1 else track.w
	if length <= 0 do return
	thumb_len := length
	pos: f32
	if limit > 0 {
		thumb_len = clamp(length * view / (view + limit), min(SCROLLBAR_MIN_THUMB, length), length)
		pos = (length - thumb_len) * offset / limit
		if scroll_sign(ui, i)[axis] < 0 do pos = length - thumb_len - pos // the content starts at the far end
	}
	thumb = track
	if axis == 1 {
		thumb.y += pos
		thumb.h = thumb_len
	} else {
		thumb.x += pos
		thumb.w = thumb_len
	}
	return track, thumb, true
}

// The bar under window point `pos`, if any: its node, axis and whether the
// point is on the thumb. Bars overlay content, so the node under the point is
// the content; its ancestors own the bars. None for a finger, which scrolls the
// content itself.
@(private)
scrollbar_at :: proc(ui: ^UI, pos: [2]f32) -> (node: u32, axis: int, on_thumb, ok: bool) {
	inside :: proc(r: Rect, p: [2]f32) -> bool {
		return p.x >= r.x && p.x < r.x + r.w && p.y >= r.y && p.y < r.y + r.h
	}
	if ui.scroll_input.by_finger do return
	for n := hit_test(ui, pos); n != 0 && reachable(ui, n); n = scroll_parent(ui, n) { // not past an open dialog
		p := to_local(ui, n, pos)
		for ax in 0 ..< 2 {
			track, thumb, shown := scrollbar_rects(ui, n, ax)
			if !shown do continue
			// Across the bar, what a press grabs reaches SCROLLBAR_HIT px from
			// the box's edge (the gap before the bar included).
			box := padding_box(ui, n)
			grab := track
			if ax == 1 {
				grab.x = max(box.x + box.w - SCROLLBAR_HIT, box.x)
				grab.w = box.x + box.w - grab.x
			} else {
				grab.y = max(box.y + box.h - SCROLLBAR_HIT, box.y)
				grab.h = box.y + box.h - grab.y
			}
			if !inside(grab, p) do continue
			// The thumb's grab is as wide; along the bar it is the thumb.
			wide := thumb
			if ax == 1 {
				wide.x, wide.w = grab.x, grab.w
			} else {
				wide.y, wide.h = grab.y, grab.h
			}
			return n, ax, inside(wide, p), true
		}
	}
	return
}

// A press on a bar: grab the thumb, or page toward the pointer on the track.
// Returns true when the press was the bar's.
@(private)
scrollbar_press :: proc(ui: ^UI, window_pos: [2]f32) -> bool {
	node, axis, on_thumb, ok := scrollbar_at(ui, window_pos)
	if !ok do return false
	pos := to_local(ui, node, window_pos)
	_, thumb, _ := scrollbar_rects(ui, node, axis)
	thumb_start := thumb.y if axis == 1 else thumb.x
	if on_thumb {
		ui.scroll_drag = {handle(ui, node), axis, pos[axis] - thumb_start}
	} else {
		scrollbar_page(ui, node, axis, pos[axis] < thumb_start)
		// Held, the track goes on paging (track_hold_tick).
		ui.scroll_input.hold = {node = handle(ui, node), axis = axis, on = true, next_ms = clock_ms(ui) + HOLD_DELAY_MS}
	}
	ui.dirty += {.Paint}
	return true
}

// One page along `axis` of `node`'s bar, toward the start of the bar or its end.
@(private)
scrollbar_page :: proc(ui: ^UI, node: u32, axis: int, toward_start: bool) {
	offset, _, view, _, _ := scroll_state(ui, node, axis)
	step := view * 0.9
	if scroll_sign(ui, node)[axis] < 0 do step = -step
	set_scroll_offset(ui, node, axis, offset - step if toward_start else offset + step)
}

// Thumb drag: the thumb follows the pointer.
@(private)
scrollbar_drag :: proc(ui: ^UI, window_pos: [2]f32) {
	d := ui.scroll_drag
	node := live(ui, d.node)
	pos := to_local(ui, node, window_pos)
	track, thumb, ok := scrollbar_rects(ui, node, d.axis)
	if !ok do return
	_, limit, _, _, _ := scroll_state(ui, node, d.axis)
	track_start, track_len := track.y if d.axis == 1 else track.x, track.h if d.axis == 1 else track.w
	thumb_len := thumb.h if d.axis == 1 else thumb.w
	if track_len <= thumb_len do return
	at := (pos[d.axis] - d.grab - track_start) / (track_len - thumb_len) * limit
	set_scroll_offset(ui, node, d.axis, limit - at if scroll_sign(ui, node)[d.axis] < 0 else at)
}

// Dragging a text selection past the edge of a textarea or a scroll
// container scrolls it toward the pointer (a textarea in a document only while the
// selection is within it and it has more to show), along a textarea's block axis, a
// container's y: WHEEL_STEP px per 16 ms at most, less nearer the edge, on
// each pointer move and, while the pointer rests there, on each frame
// (`autoscroll_tick`, `ticked`: the update that ticks it is running).
@(private)
autoscroll_selection :: proc(ui: ^UI, i: u32, pos: [2]f32, ticked := false) {
	scroller := i if ui.nodes[i].kind == .Textarea else 0
	if scroller != 0 && field_opts(ui, i).document != {} {
		_, limit, _, _, _ := scroll_state(ui, i, 0 if vertical_text(ui, i) else 1)
		if in_document_selection(ui, i) || limit <= 0 do scroller = 0
	}
	if scroller == 0 {
		for a := scroll_parent(ui, i); a != 0; a = scroll_parent(ui, a) {
			if user_scrollable(ui, a, 1) {
				scroller = a
				break
			}
		}
	}
	if scroller == 0 do return
	axis := 0 if scroller == i && vertical_text(ui, i) else 1
	box := padding_box(ui, scroller)
	lp := to_local(ui, scroller, pos)
	start, size := axis_span(box, axis)
	over: f32
	if lp[axis] < start do over = lp[axis] - start
	if lp[axis] > start + size do over = lp[axis] - (start + size)
	s := &ui.scroll_input
	if over == 0 {
		s.auto_live = false
		return
	}
	// The step is for the time since the last one (a paused clock: one frame).
	now := clock_ms(ui)
	dt: f32 = 16
	if s.auto_ms > 0 && now > s.auto_ms do dt = f32(min(now - s.auto_ms, 64))
	if ticked && !(now > s.auto_ms) do return
	s.auto_ms, s.auto_live = now, true
	offset, _, _, _, _ := scroll_state(ui, scroller, axis)
	set_scroll_offset(ui, scroller, axis, offset + clamp(over * scroll_sign(ui, scroller)[axis], -WHEEL_STEP, WHEEL_STEP) * dt / 16)
	if ticked {
		s.reselect = true // the selection follows on the next frame
		return
	}
	update(ui)
	// The update can remove the node (a list recycles the row it is in when
	// the scroll moves away from it): the selection ended with it.
	if live(ui, ui.selecting) != i do return
	select_drag(ui, i, pos)
}

// The overlay bars of node `i`, over its content.
@(private)
paint_scrollbars :: proc(ui: ^UI, i: u32, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	s := ui.nodes[i].style
	for axis in 0 ..< 2 {
		track, thumb, ok := scrollbar_rects(ui, i, axis)
		if !ok do continue
		opacity := opacity
		// An auto bar the pointer left or scrolling stopped fades out.
		if s.overflow[axis] != .Scroll && !bar_hovered(ui, i) && !(live(ui, ui.scroll_drag.node) == i && ui.scroll_drag.axis == axis) {
			opacity *= bar_level(ui, i)
		}
		radius := (track.w if axis == 1 else track.h) * scale / 2
		if s.scrollbar_track[3] > 0 {
			append(out, Draw_Rect{rect = snap(scaled(track, scale)), radii = radius, fill = s.scrollbar_track, opacity = opacity})
		}
		color := s.scrollbar_thumb
		if color == {} {
			color = {128, 128, 128, 150}
			if live(ui, ui.scroll_drag.node) == i && ui.scroll_drag.axis == axis do color[3] = 210
		}
		append(out, Draw_Rect{rect = snap(scaled(thumb, scale)), radii = radius, fill = color, opacity = opacity})
	}
}


// Called by `update` while a selection drag rests past a container's edge:
// scrolls on with the clock, then lets the selection follow the content.
@(private)
autoscroll_tick :: proc(ui: ^UI) {
	s := &ui.scroll_input
	i := live(ui, ui.selecting)
	if i == 0 {
		s.auto_live, s.reselect = false, false
		return
	}
	if s.reselect {
		s.reselect = false
		select_drag(ui, i, ui.pointer)
	}
	if s.auto_live do autoscroll_selection(ui, i, ui.pointer, true)
}

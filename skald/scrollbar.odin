package skald

// Overlay scrollbars for scroll containers (overflow auto or scroll) and
// textareas: a thumb drawn over the content at the right or bottom edge of
// the padding box. `overflow: scroll` shows it always; otherwise it shows
// while the box is hovered or its thumb dragged. Pressing the thumb drags it;
// pressing the track pages toward the pointer. CSS: `scrollbar-width: auto |
// thin | none`, `scrollbar-color: auto | THUMB TRACK`.

@(private)
SCROLLBAR_AUTO :: 8
@(private)
SCROLLBAR_THIN :: 5
@(private)
SCROLLBAR_INSET :: 2      // gap between the bar and the box's edges
@(private)
SCROLLBAR_MIN_THUMB :: 24

@(private)
Scroll_Drag :: struct {
	node: Node, // {} = no thumb is being dragged
	axis: int,
	grab: f32, // pointer offset from the thumb's start along the axis
}

// Where node `i` scrolls along `axis`: offset, limit, viewport length and the
// box its bar lives in. `has` is false when it does not scroll there (or
// never shows a bar: overflow hidden, an input). A textarea's text scrolls
// along its block axis (x in vertical writing); its offset and limit count
// from the start of its content (see scroll_sign).
@(private)
scroll_state :: proc(ui: ^UI, i: u32, axis: int) -> (offset, limit, view: f32, box: Rect, has: bool) {
	n := &ui.nodes[i]
	if n.kind == .Textarea {
		if axis != textarea_axis(ui, i) do return
		line_h := node_line_height(ui, i)
		c := input_content(ui, i) // logical: c.h runs along the block axis
		limit = max(0, f32(max(n.line_count, 1)) * line_h - c.h)
		return node_ext(ui, i).text_scroll.y, limit, c.h, padding_box(ui, i), limit > 0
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
		if v == node_ext(ui, i).text_scroll.y do return
		set_text_scroll(ui, i, 1, v)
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
	s := &ui.nodes[i].style
	if s.scrollbar_width == .None || s.display == .None do return
	offset, limit, view, box, has := scroll_state(ui, i, axis)
	if !has do return
	dragging := live(ui, ui.scroll_drag.node) == i && ui.scroll_drag.axis == axis
	if !(s.overflow[axis] == .Scroll || .Hover in ui.nodes[i].flags || dragging) do return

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
// the content; its ancestors own the bars.
@(private)
scrollbar_at :: proc(ui: ^UI, pos: [2]f32) -> (node: u32, axis: int, on_thumb, ok: bool) {
	inside :: proc(r: Rect, p: [2]f32) -> bool {
		return p.x >= r.x && p.x < r.x + r.w && p.y >= r.y && p.y < r.y + r.h
	}
	for n := hit_test(ui, pos); n != 0 && reachable(ui, n); n = scroll_parent(ui, n) { // not past an open dialog
		p := to_local(ui, n, pos)
		for ax in 0 ..< 2 {
			track, thumb, shown := scrollbar_rects(ui, n, ax)
			if shown && inside(track, p) do return n, ax, inside(thumb, p), true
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
		offset, _, view, _, _ := scroll_state(ui, node, axis)
		step := view * 0.9
		if scroll_sign(ui, node)[axis] < 0 do step = -step
		set_scroll_offset(ui, node, axis, offset - step if pos[axis] < thumb_start else offset + step)
	}
	ui.dirty += {.Paint}
	return true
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
// container scrolls it toward the pointer (on each pointer move), along a
// textarea's block axis, a container's y.
@(private)
autoscroll_selection :: proc(ui: ^UI, i: u32, pos: [2]f32) {
	scroller := i if ui.nodes[i].kind == .Textarea else 0
	if scroller == 0 {
		for a := scroll_parent(ui, i); a != 0; a = scroll_parent(ui, a) {
			if user_scrollable(ui, a, 1) {
				scroller = a
				break
			}
		}
	}
	if scroller == 0 do return
	axis := textarea_axis(ui, i) if scroller == i else 1
	box := padding_box(ui, scroller)
	lp := to_local(ui, scroller, pos)
	start, size := axis_span(box, axis)
	over: f32
	if lp[axis] < start do over = lp[axis] - start
	if lp[axis] > start + size do over = lp[axis] - (start + size)
	if over == 0 do return
	offset, _, _, _, _ := scroll_state(ui, scroller, axis)
	set_scroll_offset(ui, scroller, axis, offset + clamp(over * scroll_sign(ui, scroller)[axis], -WHEEL_STEP, WHEEL_STEP))
	update(ui)
	// The update can remove the node (a list recycles the row it is in when
	// the scroll moves away from it): the selection ended with it.
	if live(ui, ui.selecting) != i do return
	select_drag(ui, i, pos)
}

// The overlay bars of node `i`, over its content.
@(private)
paint_scrollbars :: proc(ui: ^UI, i: u32, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	s := &ui.nodes[i].style
	for axis in 0 ..< 2 {
		track, thumb, ok := scrollbar_rects(ui, i, axis)
		if !ok do continue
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


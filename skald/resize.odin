package skald

import raster "raster"

// CSS `resize`: a box that clips (overflow other than visible), or a
// textarea, with `resize` other than none shows a grip in its padding box's
// bottom-right corner. Dragging it sizes the box's border box; the size is
// kept in Node_Data.resized and the cascade applies it over width and height
// (min-/max- still apply).

@(private)
RESIZER :: 12 // the grip's side, logical px

@(private)
Resize_Drag :: struct {
	node:  Node,
	grab:  [2]f32,    // the pointer at the press, window px
	size:  [2]f32,    // the border-box size at the press
	solve: [2][2]f32, // solve[k]: the change of the size along axis k per window px the pointer moved since the press (x, y)
}

// Whether node `i` shows a resizer.
@(private)
resizable :: proc(ui: ^UI, i: u32) -> bool {
	s := ui.nodes[i].style
	if s.resize == .None || s.display == .None || s.visibility != .Visible do return false
	return ui.nodes[i].kind == .Textarea || s.overflow != {.Visible, .Visible}
}

// The grip: the padding box's bottom-right corner.
@(private)
resizer_rect :: proc(ui: ^UI, i: u32) -> Rect {
	pb := padding_box(ui, i)
	side := min(RESIZER, pb.w, pb.h)
	return {pb.x + pb.w - side, pb.y + pb.h - side, side, side}
}

// The resizable box whose grip is under window point `pos`, 0 if none.
@(private)
resizer_at :: proc(ui: ^UI, pos: [2]f32) -> u32 {
	for n := hit_test(ui, pos); n != 0; n = scroll_parent(ui, n) {
		if !resizable(ui, n) do continue
		p := to_local(ui, n, pos)
		r := resizer_rect(ui, n)
		if p.x >= r.x && p.y >= r.y && p.x < r.x + r.w && p.y < r.y + r.h do return n
	}
	return 0
}

// Which physical axes (x, y) node `i` resizes along: block and inline
// are its writing mode's (block is horizontal in vertical writing).
@(private)
resize_axes :: proc(ui: ^UI, i: u32) -> [2]bool {
	s := ui.nodes[i].style
	vertical := is_vertical(s.writing_mode)
	switch s.resize {
	case .None:       return {}
	case .Both:       return {true, true}
	case .Horizontal: return {true, false}
	case .Vertical:   return {false, true}
	case .Block:      return {vertical, !vertical}
	case .Inline:     return {!vertical, vertical}
	}
	return {}
}

// The cursor over (or while dragging) node `i`'s grip.
@(private)
resize_cursor :: proc(ui: ^UI, i: u32) -> Cursor {
	axes := resize_axes(ui, i)
	if !axes.y do return .Ew_Resize
	if !axes.x do return .Ns_Resize
	return .Nwse_Resize
}

// A press on a grip starts resizing that box. The drag is anchored in the
// window at the press (resize_solve), so the box's transforms, which move
// as it changes size (their origin is in it), do not feed back into it.
@(private)
resize_press :: proc(ui: ^UI, pos: [2]f32) -> bool {
	n := resizer_at(ui, pos)
	if n == 0 do return false
	r := ui.nodes[n].rect
	ui.resizing = {handle(ui, n), pos, {r.w, r.h}, resize_solve(ui, n)}
	return true
}

// How the size of node `i`'s border box changes with the pointer's moves
// in the window so that its grip stays under the pointer through its and
// its ancestors' transforms: the inverse of how the grip moves as the box
// grows (a transform about the box's center moves it half as far as one
// about its corner), or with one axis resizing, the move along the grip's
// path. Where growing does not move the grip (turned half around about its
// center), the pointer's move in the box's frame.
@(private)
resize_solve :: proc(ui: ^UI, i: u32) -> (solve: [2][2]f32) {
	r := ui.nodes[i].rect
	up := ancestor_xf(ui, i, 1)
	grip :: proc(ui: ^UI, i: u32, up: Affine, r: Rect) -> [2]f32 {
		p := raster.affine_apply(box_matrix(ui, i, r, 1), r.x + r.w, r.y + r.h)
		return raster.affine_apply(up, p.x, p.y)
	}
	at := grip(ui, i, up, r)
	// Affine in the size: one px each way gives the columns.
	j := [2][2]f32{grip(ui, i, up, {r.x, r.y, r.w + 1, r.h}) - at, grip(ui, i, up, {r.x, r.y, r.w, r.h + 1}) - at}
	axes := resize_axes(ui, i)
	EPS :: 1e-4
	if axes.x != axes.y {
		col := j[0] if axes.x else j[1]
		if n := col.x * col.x + col.y * col.y; n > EPS {
			solve[0 if axes.x else 1] = col / n
			return
		}
	} else if det := j[0].x * j[1].y - j[1].x * j[0].y; abs(det) > EPS {
		solve[0] = [2]f32{j[1].y, -j[1].x} / det
		solve[1] = [2]f32{-j[0].y, j[0].x} / det
		return
	}
	m := full_xf(ui, i, 1)
	if inv, ok := raster.affine_invert(m); ok {
		solve[0] = {inv.a, inv.c}
		solve[1] = {inv.b, inv.d}
	}
	return
}

// The held grip follows the pointer, down to the edges plus the grip.
@(private)
resize_drag :: proc(ui: ^UI, pos: [2]f32) {
	d := ui.resizing
	i := live(ui, d.node)
	n := &ui.nodes[i]
	move := pos - d.grab
	size := d.size + {d.solve[0].x * move.x + d.solve[0].y * move.y, d.solve[1].x * move.x + d.solve[1].y * move.y}
	least := laid_out_edges(ui, i) + RESIZER
	axes := resize_axes(ui, i)
	// (No longer than a length can be: the pointer may be anywhere, `drag` to 3e38.)
	if axes.x do n.resized.x = max(clamp_length(size.x), least.x)
	if axes.y do n.resized.y = max(clamp_length(size.y), least.y)
	mark_self(ui, i) // its size, not what selectors match
}

// The grip: a triangle of small squares in the text color, half opaque.
@(private)
paint_resizer :: proc(ui: ^UI, i: u32, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	r := resizer_rect(ui, i)
	c := ui.nodes[i].style.color
	c[3] /= 2
	x1, y1 := r.x + r.w - 2, r.y + r.h - 2
	for row in 1 ..= 3 do for col in 1 ..= 4 - row {
		dot := Rect{x1 - f32(col) * 4 + 2, y1 - f32(row) * 4 + 2, 2, 2}
		append(out, Draw_Rect{rect = snap(scaled(dot, scale)), fill = c, opacity = opacity})
	}
}

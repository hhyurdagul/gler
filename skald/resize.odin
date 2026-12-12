package skald

// CSS `resize`: a box that clips (overflow other than visible), or a
// textarea, with `resize` other than none shows a grip in its padding box's
// bottom-right corner. Dragging it sizes the box's border box; the size is
// kept in Node_Data.resized and the cascade applies it over width and height
// (min-/max- still apply).

@(private)
RESIZER :: 12 // the grip's side, logical px

Resize_Drag :: struct {
	node: u32,
	grab: [2]f32, // the pointer at the press, in the node's space
	size: [2]f32, // the border-box size at the press
}

// Whether node `i` shows a resizer.
@(private)
resizable :: proc(ui: ^UI, i: u32) -> bool {
	s := &ui.nodes[i].style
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
	s := &ui.nodes[i].style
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

// A press on a grip starts resizing that box.
@(private)
resize_press :: proc(ui: ^UI, pos: [2]f32) -> bool {
	n := resizer_at(ui, pos)
	if n == 0 do return false
	r := ui.nodes[n].rect
	ui.resizing = {n, to_local(ui, n, pos), {r.w, r.h}}
	return true
}

// The held grip follows the pointer, down to the edges plus the grip.
@(private)
resize_drag :: proc(ui: ^UI, pos: [2]f32) {
	d := ui.resizing
	n := &ui.nodes[d.node]
	size := d.size + (to_local(ui, d.node, pos) - d.grab)
	least := edge_sum(&n.style) + RESIZER
	axes := resize_axes(ui, d.node)
	if axes.x do n.resized.x = max(size.x, least.x)
	if axes.y do n.resized.y = max(size.y, least.y)
	mark_self(ui, d.node) // its size, not what selectors match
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

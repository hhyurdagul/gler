package skald

import "core:math"

// Zooming by hand: two fingers pinching on a touchpad or a touch screen, or the
// wheel with Primary held, over a node the app made zoomable. The app gets the
// factor and does the rest (a map, a photo, a drawing): Skald scales nothing by
// itself.

// A notch of the wheel with Primary held zooms by this.
@(private)
ZOOM_NOTCH :: 1.2

// Makes `node` zoomable: a pinch over it, or the wheel with Primary (Ctrl,
// Command on a Mac) held, becomes Zoom events for it instead of scrolling.
// Elsewhere the two do what they did: the wheel scrolls, a pinch nothing (in a
// browser the page zooms). What was at the point `ev.pos - ev.moved` should be
// at `ev.pos` after:
//
//	case .Zoom:
//		p := ev.local
//		app.offset = p - (p - ev.moved - app.offset) * ev.zoom
//		app.scale *= ev.zoom
set_zoomable :: proc(ui: ^UI, node: Node, on: bool, loc := #caller_location) {
	set_bit(ui, index_of(ui, node, loc), .Zoomable, on)
}

// Zooms the node under `pos` that is zoomable by `factor` (2: twice as large)
// about that point, as a pinch step whose center `moved` to it does; false when
// there is none.
pointer_zoom :: proc(ui: ^UI, pos: [2]f32, factor: f32, moved := [2]f32{}) -> bool {
	if !(factor > 0) || factor > max(f32) do return false
	update(ui)
	z := zoomable_at(ui, pos)
	if z == 0 do return false
	if factor == 1 && moved == {} do return true
	record_zoom(ui, pos, factor)
	dismiss_tooltip(ui)
	stop_fling(ui)
	r := ui.nodes[z].rect
	append(&ui.events, Event{kind = .Zoom, node = handle(ui, z), pos = pos, local = to_local(ui, z, pos) - {r.x, r.y}, zoom = factor, moved = moved})
	return true
}

// The zoomable node under `pos`, 0 for none.
@(private)
zoomable_at :: proc(ui: ^UI, pos: [2]f32) -> u32 {
	hit := hit_test(ui, pos)
	if hit == 0 || !reachable(ui, hit) do return 0
	for n := hit; n != 0; n = ui.nodes[n].parent do if .Zoomable in ui.nodes[n].bits {
		return n if .Disabled not_in ui.nodes[n].flags else 0
	}
	return 0
}

// ---- Two fingers on a touch screen (one: fling.odin)

@(private)
Pinch :: struct {
	on: bool,
	at: [2][2]f32, // the fingers
}

// A second finger went down at `pos` while the first is: over something
// zoomable the two pinch it from now on, whatever the first had begun (a
// scroll, a press) is called off. Else it is ignored.
touch_second_down :: proc(ui: ^UI, pos: [2]f32) {
	t := &ui.scroll_input
	if !t.touching || t.pinch.on do return
	update(ui)
	first := t.last
	if zoomable_at(ui, (first + pos) / 2) == 0 {
		t.down_ms = max(i64) / 2 // two fingers hold nothing
		return
	}
	touch_cancel(ui)
	t.pinch = {on = true, at = {first, pos}}
}

// The second finger moved to `pos`.
touch_second_move :: proc(ui: ^UI, pos: [2]f32) {
	if ui.scroll_input.pinch.on do pinch_move(ui, 1, pos)
}

// The second finger lifted, or was taken away: the pinch is over. The first
// does nothing more until it lifts too.
touch_second_up :: proc(ui: ^UI) {
	ui.scroll_input.pinch = {}
}

@(private)
pinch_move :: proc(ui: ^UI, finger: int, pos: [2]f32) {
	p := &ui.scroll_input.pinch
	was := p.at
	p.at[finger] = pos
	apart :: proc(at: [2][2]f32) -> f32 {
		d := at[1] - at[0]
		return max(math.sqrt(d.x * d.x + d.y * d.y), 1)
	}
	center := (p.at[0] + p.at[1]) / 2
	pointer_zoom(ui, center, apart(p.at) / apart(was), center - (was[0] + was[1]) / 2)
}

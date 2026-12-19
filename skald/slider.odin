package skald

import "core:fmt"
import "core:math"
import "core:strconv"

// Sliders: a track across the content box, filled with an opaque
// `accent-color` up to the thumb and tinted with the text color (30% alpha)
// after it; the thumb is an `accent-color` disc with a white ring, about 1em
// across. Pressing the track moves the thumb there (pressing the thumb
// keeps it under the pointer) and drags it; Left/Down and Right/Up move one
// step, PageDown/PageUp a tenth of the range, Home/End to the ends. Every
// change reports a Change event. The value is also the node's text
// (formatted with as many decimals as the step and the minimum have), so `tree`, `expect`
// and diffs show it.

// The slider's value.
slider_value :: proc(ui: ^UI, node: Node, loc := #caller_location) -> f64 {
	return node_ext(ui, index_of(ui, node, loc)).value
}

// Sets the value, snapped to the step and the range (no Change event: the
// app did it).
set_slider_value :: proc(ui: ^UI, node: Node, value: f64, loc := #caller_location) {
	i := index_of(ui, node, loc)
	assert(ui.nodes[i].kind == .Slider, "skald: set_slider_value needs a slider", loc)
	set_value(ui, i, snap_value(ui, i, value))
}

// Sets the range to [min, max] (max below min counts as min), keeping the
// step; the value is snapped into it (no Change event: the app did it).
set_slider_range :: proc(ui: ^UI, node: Node, min, max: f64, loc := #caller_location) {
	i := index_of(ui, node, loc)
	assert(ui.nodes[i].kind == .Slider, "skald: set_slider_range needs a slider", loc)
	r := [2]f64{min, min if max < min else max}
	if r == node_ext(ui, i).range do return
	make_ext(ui, i).range = r
	set_value(ui, i, snap_value(ui, i, node_ext(ui, i).value))
	if text := format_value(ui, i, context.temp_allocator); text != ui.nodes[i].text {
		// The new minimum can change the decimals of an unchanged value.
		delete(ui.nodes[i].text, ui.allocator)
		ui.nodes[i].text = clone(text, ui.allocator)
	}
	ui.dirty += {.Paint}
}

// The slider's range.
slider_range :: proc(ui: ^UI, node: Node, loc := #caller_location) -> (min, max: f64) {
	r := node_ext(ui, index_of(ui, node, loc)).range
	return r[0], r[1]
}

@(private)
set_value :: proc(ui: ^UI, i: u32, v: f64) {
	if v == node_ext(ui, i).value do return
	make_ext(ui, i).value = v
	delete(ui.nodes[i].text, ui.allocator)
	ui.nodes[i].text = format_value(ui, i, ui.allocator)
	ui.dirty += {.Paint}
}

// The user moved slider `i` toward `v`: snaps it, and reports a Change
// event when the value changed.
@(private)
slide_to :: proc(ui: ^UI, i: u32, v: f64) {
	if .Disabled in ui.nodes[i].flags do return
	next := snap_value(ui, i, v)
	if next == node_ext(ui, i).value do return
	set_value(ui, i, next)
	append(&ui.events, Event{kind = .Change, node = handle(ui, i)})
}

// `v` clamped to the range and rounded to the nearest step from the minimum
// (the last whole step when the range is not a multiple of it), at the
// decimals the step and the minimum need.
@(private)
snap_value :: proc(ui: ^UI, i: u32, v: f64) -> f64 {
	lo, hi := node_ext(ui, i).range[0], node_ext(ui, i).range[1]
	x := clamp(v, lo, hi)
	step := node_ext(ui, i).step
	if step <= 0 do return x
	p := math.pow(10, f64(value_decimals(ui, i)))
	k := math.round((x - lo) / step)
	// Rounded at the decimals the values have before it is compared with the
	// maximum, or 3 * 0.1 (0.30000000000000004) would put 0.3 past it.
	x = math.round((lo + k * step) * p) / p
	if x > hi do x = math.round((lo + (k - 1) * step) * p) / p // the last whole step
	return clamp(x, lo, hi)
}

// Decimals the values of slider `i` (`min + k * step`) are shown and rounded
// at: those of the step and of the minimum, which the grid starts from.
@(private)
value_decimals :: proc(ui: ^UI, i: u32) -> int {
	return max(step_decimals(node_ext(ui, i).step), step_decimals(node_ext(ui, i).range[0]))
}

// Decimals a step needs: 0 for 1 or 5, 1 for 0.5, 2 for 0.25 (at most 9).
// A value is whole at `d` decimals when what is left is float error: within
// 1e-9, or a few units in the last place of a large value (1000000000.25
// has two decimals; a tolerance growing with the value, 1e-9 of it, would
// call it whole).
@(private)
step_decimals :: proc(step: f64) -> int {
	for d in 0 ..< 9 {
		scaled := step * math.pow(10, f64(d))
		if abs(scaled - math.round(scaled)) <= max(1e-9, abs(scaled) * 8 * math.F64_EPSILON) do return d
	}
	return 9
}

@(private)
format_value :: proc(ui: ^UI, i: u32, allocator := context.allocator) -> string {
	v := node_ext(ui, i).value
	if v == 0 do v = 0 // no "-0"
	if node_ext(ui, i).step > 0 do return fmt.aprintf("%.*f", value_decimals(ui, i), v, allocator = allocator)
	buf: [64]byte
	return clone(float_text(buf[:], v), allocator)
}

// Shortest text that reads back as `v` ("0.5", "40", "-2"), in `buf`.
@(private)
float_text :: proc(buf: []byte, v: f64) -> string {
	s := strconv.write_float(buf, v, 'g', -1, 64)
	return s[1:] if len(s) > 0 && s[0] == '+' else s
}

// Diameter of the thumb: about 1em.
@(private)
thumb_size :: proc(ui: ^UI, i: u32) -> f32 {
	return math.round(ui.nodes[i].style.font_size * 1.15)
}

// Where the thumb's center sits for the current value, along the track.
@(private)
thumb_x :: proc(ui: ^UI, i: u32) -> f32 {
	c := input_content(ui, i)
	d := thumb_size(ui, i)
	lo, hi := node_ext(ui, i).range[0], node_ext(ui, i).range[1]
	t := f32((node_ext(ui, i).value - lo) / (hi - lo)) if hi > lo else 0
	return c.x + d / 2 + t * max(c.w - d, 0)
}

// The value whose thumb center is at window x.
@(private)
slider_value_at :: proc(ui: ^UI, i: u32, x: f32) -> f64 {
	c := input_content(ui, i)
	d := thumb_size(ui, i)
	room := c.w - d
	t: f32 = 0
	if room > 0 do t = clamp((x - c.x - d / 2) / room, 0, 1)
	lo, hi := node_ext(ui, i).range[0], node_ext(ui, i).range[1]
	return lo + f64(t) * (hi - lo)
}

// A press on slider `i` at `x`: the thumb follows the pointer until the
// release. Pressed on the thumb, it keeps its offset from the pointer.
@(private)
slider_press :: proc(ui: ^UI, i: u32, x: f32) {
	if .Disabled in ui.nodes[i].flags do return
	cx := thumb_x(ui, i)
	ui.slide_grab = x - cx if abs(x - cx) <= thumb_size(ui, i) / 2 else 0
	ui.sliding = handle(ui, i)
	slide_to(ui, i, slider_value_at(ui, i, x - ui.slide_grab))
}

// Keys on a focused slider. Returns true when used.
@(private)
slider_key :: proc(ui: ^UI, i: u32, key: Key, mods: Mods) -> bool {
	if mods != {} || .Disabled in ui.nodes[i].flags do return false
	lo, hi := node_ext(ui, i).range[0], node_ext(ui, i).range[1]
	unit := node_ext(ui, i).step if node_ext(ui, i).step > 0 else (hi - lo) / 100
	page := max(unit, (hi - lo) / 10)
	v := node_ext(ui, i).value
	#partial switch key {
	case .Left, .Down:   v -= unit
	case .Right, .Up:    v += unit
	case .Page_Down:     v -= page
	case .Page_Up:       v += page
	case .Home:          v = lo
	case .End:           v = hi
	case:                return false
	}
	slide_to(ui, i, v)
	return true
}

@(private)
paint_slider :: proc(ui: ^UI, i: u32, s: ^Style, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	c := input_content(ui, i)
	d := thumb_size(ui, i)
	cy := c.y + c.h / 2
	th := max(2, math.round(d * 0.25))
	accent := s.accent_color
	accent[3] = 255
	track := s.color
	track[3] = u8(f32(track[3]) * 0.3)
	tx := thumb_x(ui, i)
	bar := Rect{c.x, cy - th / 2, c.w, th}
	append(out, Draw_Rect{rect = snap(scaled(bar, scale)), radii = th * scale / 2, fill = track, opacity = opacity})
	filled := Rect{c.x, bar.y, tx - c.x, th}
	if filled.w > 0 do append(out, Draw_Rect{rect = snap(scaled(filled, scale)), radii = th * scale / 2, fill = accent, opacity = opacity})
	ring := max(1, math.floor(2 * scale))
	thumb := Rect{tx - d / 2, cy - d / 2, d, d}
	append(out, Draw_Rect{rect = snap(scaled(thumb, scale)), radii = d * scale / 2, fill = accent, border = {ring, ring, ring, ring}, border_colors = all_sides({255, 255, 255, 255}), opacity = opacity})
}

// Snapshot detail of a slider: its range and step.
@(private)
slider_info :: proc(ui: ^UI, i: u32, allocator := context.allocator) -> string {
	x := node_ext(ui, i)
	buf: [3][64]byte
	return fmt.aprintf("min=%s max=%s step=%s", float_text(buf[0][:], x.range[0]), float_text(buf[1][:], x.range[1]), float_text(buf[2][:], x.step), allocator = allocator)
}

package gler

import "core:math"
import raster "raster"

// Dragging something out of the app: a file from a list onto the desktop, a
// picture into a chat, text into an editor. A node is made draggable; when the
// user drags it the app hears of it (Drag_Start) and says what is dragged
// (`start_drag`); the system takes over from there, and at the end tells
// whether something took it (Drag_End). Dropping on the app's own window is a
// Drop event as from anywhere else.
//
// Each system has its own way (window_drag_start in the drag_* files); without
// a window, or driven by commands, the pointer's release drops it on the node
// there.

@(private)
Drag_Phase :: enum u8 {
	None,
	Pressed, // on something draggable
	Started, // moved: the app was told, and may say what it is
	Going,
}

@(private)
Drag_Out :: struct {
	phase:     Drag_Phase,
	node:      Node,
	from:      [2]f32, // where it was pressed
	simulated: bool,   // no system behind it (no window, a command's press)
	released:  bool,   // the button was up before the app answered, at `to`
	to:        [2]f32,
	using data: Drag_Data,
}

// What is dragged (owned by the UI until the drag is over).
@(private)
Drag_Data :: struct {
	text:  string,
	files: []string, // whole paths
	png:   []byte,
}

// Makes `node` draggable: pressed and moved a little with the left button it
// raises a Drag_Start event instead of a click or a selection of its text. A
// control in it keeps its presses. On a touch screen a finger scrolls as before.
//
//	case .Drag_Start:
//		file := app.files[ev.action.data]
//		if err := gler.start_drag(ui, files = {file.path}); err != "" do show(err)
set_draggable :: proc(ui: ^UI, node: Node, on: bool, loc := #caller_location) {
	set_bit(ui, index_of(ui, node, loc), .Draggable, on)
	if on do ui.drags_out = true
}

// Says what the user drags, in answer to a Drag_Start event: `files` (paths),
// `text`, `image` (a name `add_image` or a canvas has, given as PNG), or
// several, of which the place it is dropped on takes what it can. The pointer
// carries a picture of the node. In a browser only text and an image go to
// other programs. Returns why it could not begin, "" when it did: a Drag_End
// event tells how it ended (also when the button was up again before this could
// begin). Answer in the handler: a browser takes nothing later.
@(require_results)
start_drag :: proc(ui: ^UI, text := "", files: []string = nil, image := "") -> string {
	d := &ui.drag_out
	if d.phase != .Started do return "nothing is being dragged: start_drag answers a Drag_Start event"
	if text == "" && len(files) == 0 && image == "" {
		d.phase = .None
		return "nothing to drag"
	}
	png: []byte
	if image != "" {
		p := lookup_image(ui, image)
		if p.w == 0 || len(p.pixels) < p.w * p.h {
			d.phase = .None
			return "no such image"
		}
		c := raster.Canvas{w = p.w, h = p.h, pixels = p.pixels[:p.w * p.h]}
		png, _ = raster.encode_png(&c, ui.allocator)
	}
	d.data = {text = clone(text, ui.allocator), png = png}
	if len(files) > 0 {
		d.files = make([]string, len(files), ui.allocator)
		for f, k in files do d.files[k] = clone(absolute(f) if HAS_FILES else f, ui.allocator)
	}
	d.phase = .Going
	if d.simulated {
		if d.released do drag_out_drop(ui)
		return ""
	}
	err := DRAG_RELEASED if d.released else window_drag_start(ui, d)
	if err == DRAG_RELEASED { // a flick: it was dragged, to nowhere
		drag_out_ended(ui, false)
		return ""
	}
	if err != "" {
		drag_out_free(ui)
		return err
	}
	// The button is the system's from here on. (Not recorded: what it does to the
	// app is a drop.)
	record_forget_press(ui)
	pointer_cancel(ui)
	return ""
}

// What window_drag_start answers when the button is no longer down.
@(private)
DRAG_RELEASED :: "the button was released"

// The draggable node a press on `hit` drags: it, or its nearest ancestor that is
// draggable with no other control between. 0 for none.
@(private)
draggable_of :: proc(ui: ^UI, hit: u32) -> u32 {
	if !ui.drags_out do return 0
	for n := hit; n != 0; n = ui.nodes[n].parent {
		if .Draggable in ui.nodes[n].bits do return n if .Disabled not_in ui.nodes[n].flags else 0
		if is_operable(ui, n) do return 0
	}
	return 0
}

// A press of the left button on draggable node `i`.
@(private)
drag_out_press :: proc(ui: ^UI, i: u32, pos: [2]f32) {
	if ui.drag_out.phase == .Going do return
	ui.drag_out = {phase = .Pressed, node = handle(ui, i), from = pos, simulated = !is_window_open(ui) || ui.main.in_command}
}

// The pointer moved to `pos` with the button down.
@(private)
drag_out_move :: proc(ui: ^UI, pos: [2]f32) {
	d := &ui.drag_out
	if d.phase != .Pressed || (ODIN_OS == .JS && !d.simulated) do return // (a browser says itself when a drag begins)
	if m := pos - d.from; math.hypot(m.x, m.y) > DRAG_THRESHOLD do drag_out_begin(ui)
}

// The press became a drag: the app is asked what is dragged.
@(private)
drag_out_begin :: proc(ui: ^UI) {
	d := &ui.drag_out
	n := live(ui, d.node)
	if n == 0 {
		d.phase = .None
		return
	}
	d.phase = .Started
	// The press does nothing any more.
	ui.pressed, ui.selecting = {}, {}
	set_state_chain(ui, .Active, 0)
	r := ui.nodes[n].rect
	append(&ui.events, Event{kind = .Drag_Start, node = d.node, action = {data = ui.nodes[n].action.data}, pos = d.from, local = to_local(ui, n, d.from) - {r.x, r.y}})
}

// The button was released at `pos`.
@(private)
drag_out_release :: proc(ui: ^UI, pos: [2]f32) {
	d := &ui.drag_out
	switch d.phase {
	case .None:
	case .Pressed: d.phase = .None
	case .Started, .Going:
		if !d.simulated { // too late to begin; one that goes on is the system's
			d.released = d.phase == .Started
			return
		}
		// (The app may answer only now: a command moves and releases at once.)
		d.released, d.to = true, pos
		if d.phase == .Going do drag_out_drop(ui)
	}
}

// A drag without a system ends where the button was released.
@(private)
drag_out_drop :: proc(ui: ^UI) {
	d := &ui.drag_out
	inside := d.to.x >= 0 && d.to.y >= 0 && d.to.x < ui.size.x && d.to.y < ui.size.y
	if inside do drag_out_drop_on(ui, d.to, d)
	drag_out_ended(ui, inside)
}

// What is dragged is dropped at `at` of one of the app's own windows.
@(private)
drag_out_drop_on :: proc(ui: ^UI, at: [2]f32, d: ^Drag_Data) {
	files := make([]User_File, len(d.files), context.temp_allocator)
	for name, k in d.files {
		_, size, regular := sys_stat(name)
		files[k] = {name = name, size = int(size) if regular else -1}
	}
	pointer_drop(ui, at, files, d.text)
}

// The drag is over: `dropped` somewhere that took it, or not.
@(private)
drag_out_ended :: proc(ui: ^UI, dropped: bool) {
	if ui.drag_out.phase != .Going do return
	append(&ui.events, Event{kind = .Drag_End, node = ui.drag_out.node, dropped = dropped})
	drag_out_free(ui)
}

@(private)
drag_out_free :: proc(ui: ^UI) {
	d := &ui.drag_out
	delete(d.text, ui.allocator)
	delete(d.png, ui.allocator)
	for f in d.files do delete(f, ui.allocator)
	delete(d.files, ui.allocator)
	d^ = {}
}

// The files dragged as a list of URIs (text/uri-list), temp-allocated.
@(private)
drag_uris :: proc(files: []string) -> string {
	hex := "0123456789ABCDEF"
	out := make([dynamic]u8, context.temp_allocator)
	for f in files {
		append(&out, "file://")
		for c in transmute([]u8)f do switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '/', '-', '_', '.', '~': append(&out, c)
		case: append(&out, '%', hex[c >> 4], hex[c & 15])
		}
		append(&out, "\r\n")
	}
	return string(out[:])
}

// The longest side of the picture the pointer carries, logical px.
@(private)
DRAG_PICTURE_SIDE :: 320

// A picture of the node dragged, `scale` px to a logical px, a little
// transparent, and where in it the pointer is (px). Temp-allocated; empty for a
// node out of sight.
@(private)
drag_picture :: proc(ui: ^UI, scale: f32) -> (c: raster.Canvas, at: [2]int) {
	n := live(ui, ui.drag_out.node)
	if n == 0 do return
	box := intersect(ui.nodes[n].rect, {0, 0, ui.size.x, ui.size.y})
	from := ui.drag_out.from
	// Of a large one the part around the pointer.
	if box.w > DRAG_PICTURE_SIDE do box.x, box.w = clamp(from.x - DRAG_PICTURE_SIDE / 2, box.x, box.x + box.w - DRAG_PICTURE_SIDE), DRAG_PICTURE_SIDE
	if box.h > DRAG_PICTURE_SIDE do box.y, box.h = clamp(from.y - DRAG_PICTURE_SIDE / 2, box.y, box.y + box.h - DRAG_PICTURE_SIDE), DRAG_PICTURE_SIDE
	whole := render_at(ui, scale, context.temp_allocator)
	r := snap(scaled(box, scale))
	c = raster.crop(&whole, raster.Rect(r), context.temp_allocator)
	for &p in c.pixels do for &ch in p do ch = u8(int(ch) * 4 / 5)
	return c, {int(from.x * scale - r.x), int(from.y * scale - r.y)}
}

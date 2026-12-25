#+build darwin:default
package skald

import "base:intrinsics"
import "base:runtime"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"
import SDL "vendor:sdl3"

// Dragging out of a window on macOS: a dragging session of the content view,
// whose source object is told how it ended.

@(private)
Drag_Window :: struct {
	ui:            ^UI,
	source:        Ns_Id, // one reference, once something was dragged
	over, dropped: bool, // to be told by window_drag_poll
}

@(private = "file")
source_class: NS.Class
@(private = "file")
source_key: u8 // its address is the key of a source's Drag_Window

@(private = "file")
source_operation :: proc "c" (self: Ns_Id, cmd: NS.SEL, session: Ns_Id, where_to: NS.Integer) -> NS.UInteger {
	return 1 // NSDragOperationCopy
}

@(private = "file")
source_ended :: proc "c" (self: Ns_Id, cmd: NS.SEL, session: Ns_Id, at: NS.Point, operation: NS.UInteger) {
	d := (^Drag_Window)(objc.objc_getAssociatedObject(self, &source_key))
	if d == nil do return
	d.over, d.dropped = true, operation != 0
	context = runtime.default_context()
	window_wake(d.ui.main) // (it waits for an event, and SDL has none of this)
}

@(private)
window_drag_start :: proc(ui: ^UI, out: ^Drag_Out) -> string {
	NS.scoped_autoreleasepool()
	// (Let go already, though SDL has not said so: a session would wait for another release.)
	if objc_send(NS.UInteger, ns_class("NSEvent"), "pressedMouseButtons") & 1 == 0 do return DRAG_RELEASED
	d := &ui.window.os.drag
	window := Ns_Id(SDL.GetPointerProperty(SDL.GetWindowProperties(ui.window.os.handle), SDL.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
	if window == nil do return "the window is not one of macOS'"
	view := objc_send(Ns_Id, window, "contentView")
	if source_class == nil {
		source_class = objc.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), "SkaldDraggingSource", 0)
		ns_method(source_class, "draggingSession:sourceOperationMaskForDraggingContext:", "Q@:@q", rawptr(source_operation))
		ns_method(source_class, "draggingSession:endedAtPoint:operation:", "v@:@{CGPoint=dd}Q", rawptr(source_ended))
		objc.class_addProtocol(source_class, objc.objc_getProtocol("NSDraggingSource"))
		objc.objc_registerClassPair(source_class)
	}
	if d.source == nil {
		d.source = objc_send(Ns_Id, Ns_Id(objc.class_createInstance(source_class, 0)), "init")
		objc.objc_setAssociatedObject(d.source, &source_key, Ns_Id(d), .Assign)
	}
	d.ui, d.over = ui, false

	// (AppKit counts from the bottom, logical px as Skald's.)
	height := objc_send(NS.Rect, view, "bounds").size.height
	pic, at := drag_picture(ui, ui.window.scale)
	place := NS.Rect{origin = {NS.Float(out.from.x), height - NS.Float(out.from.y)}, size = {16, 16}}
	picture := picture_of(ui, pic.pixels, pic.w, pic.h)
	if picture != nil {
		scale := NS.Float(ui.window.scale)
		place = {{NS.Float(out.from.x) - NS.Float(at.x) / scale, height - NS.Float(out.from.y) - (NS.Float(pic.h) - NS.Float(at.y)) / scale}, {NS.Float(pic.w) / scale, NS.Float(pic.h) / scale}}
	}

	items := objc_send(Ns_Id, ns_class("NSMutableArray"), "array")
	add :: proc(items, writer: Ns_Id, place: NS.Rect, picture: Ns_Id) {
		item := objc_send(Ns_Id, objc_send(Ns_Id, ns_class("NSDraggingItem"), "alloc"), "initWithPasteboardWriter:", writer)
		objc_send(nil, item, "setDraggingFrame:contents:", place, picture if objc_send(NS.UInteger, items, "count") == 0 else nil)
		objc_send(nil, items, "addObject:", item)
		objc_send(nil, item, "release")
	}
	for f in out.files do add(items, objc_send(Ns_Id, ns_class("NSURL"), "fileURLWithPath:", ns_string(f)), place, picture)
	if out.text != "" || len(out.png) > 0 {
		one := objc_send(Ns_Id, objc_send(Ns_Id, objc_send(Ns_Id, ns_class("NSPasteboardItem"), "alloc"), "init"), "autorelease")
		if out.text != "" do objc_send(b8, one, "setString:forType:", ns_string(out.text), ns_string("public.utf8-plain-text"))
		if len(out.png) > 0 {
			data := objc_send(Ns_Id, ns_class("NSData"), "dataWithBytes:length:", rawptr(raw_data(out.png)), NS.UInteger(len(out.png)))
			objc_send(b8, one, "setData:forType:", data, ns_string("public.png"))
		}
		add(items, one, place, picture)
	}
	press := mouse_event(window, 6, {NS.Float(out.from.x), height - NS.Float(out.from.y)}) // NSEventTypeLeftMouseDragged
	session := objc_send(Ns_Id, view, "beginDraggingSessionWithItems:event:source:", items, press, d.source)
	if session == nil do return "the drag could not begin"
	return ""
}

@(private = "file")
mouse_event :: proc(window: Ns_Id, type: NS.UInteger, at: NS.Point) -> Ns_Id {
	info := objc_send(Ns_Id, ns_class("NSProcessInfo"), "processInfo")
	return objc_send(
		Ns_Id, ns_class("NSEvent"), "mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:eventNumber:clickCount:pressure:",
		type, at, NS.UInteger(0), objc_send(f64, info, "systemUptime"), objc_send(NS.Integer, window, "windowNumber"), Ns_Id(nil), NS.Integer(0), NS.Integer(1), f32(1),
	)
}

// An NSImage of w x h premultiplied px, nil for none.
@(private = "file")
picture_of :: proc(ui: ^UI, pixels: [][4]u8, w, h: int) -> Ns_Id {
	if w == 0 || h == 0 do return nil
	rep := objc_send(
		Ns_Id, objc_send(Ns_Id, ns_class("NSBitmapImageRep"), "alloc"),
		"initWithBitmapDataPlanes:pixelsWide:pixelsHigh:bitsPerSample:samplesPerPixel:hasAlpha:isPlanar:colorSpaceName:bytesPerRow:bitsPerPixel:",
		rawptr(nil), NS.Integer(w), NS.Integer(h), NS.Integer(8), NS.Integer(4), b8(true), b8(false), ns_string("NSDeviceRGBColorSpace"), NS.Integer(w * 4), NS.Integer(32),
	)
	if rep == nil do return nil
	defer objc_send(nil, rep, "release")
	copy(objc_send([^][4]u8, rep, "bitmapData")[:w * h], pixels)
	size := NS.Size{NS.Float(w) / NS.Float(ui.window.scale), NS.Float(h) / NS.Float(ui.window.scale)}
	image := objc_send(Ns_Id, objc_send(Ns_Id, ns_class("NSImage"), "alloc"), "initWithSize:", size)
	objc_send(nil, image, "addRepresentation:", rep)
	return objc_send(Ns_Id, image, "autorelease")
}

@(private)
window_drag_poll :: proc(ui: ^UI) {
	d := &ui.window.os.drag
	if !d.over do return
	d.over = false
	// SDL never hears of the release: the session had the mouse.
	NS.scoped_autoreleasepool()
	window := Ns_Id(SDL.GetPointerProperty(SDL.GetWindowProperties(ui.window.os.handle), SDL.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
	app := objc_send(Ns_Id, ns_class("NSApplication"), "sharedApplication")
	objc_send(nil, app, "postEvent:atStart:", mouse_event(window, 2, {}), b8(false)) // NSEventTypeLeftMouseUp
	drag_out_ended(ui, d.dropped)
}

// SDL heard of the release: the session had not begun to look for it, and would go on
// until another.
@(private)
window_drag_released :: proc(ui: ^UI, at: [2]f32) {
	if ui.drag_out.phase != .Going || ui.window.os.drag.over do return
	NS.scoped_autoreleasepool()
	window := Ns_Id(SDL.GetPointerProperty(SDL.GetWindowProperties(ui.window.os.handle), SDL.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
	if window == nil do return
	height := objc_send(NS.Rect, objc_send(Ns_Id, window, "contentView"), "bounds").size.height
	app := objc_send(Ns_Id, ns_class("NSApplication"), "sharedApplication")
	objc_send(nil, app, "postEvent:atStart:", mouse_event(window, 2, {NS.Float(at.x), height - NS.Float(at.y)}), b8(false)) // NSEventTypeLeftMouseUp
}

@(private)
window_drag_watch :: proc(ui: ^UI) {}

@(private)
window_drag_close :: proc(ui: ^UI) {
	d := &ui.window.os.drag
	if d.source == nil do return
	objc.objc_setAssociatedObject(d.source, &source_key, nil, .Assign) // (a session that goes on may keep it)
	objc_send(nil, d.source, "release")
	d^ = {}
}

@(private = "file")
ns_class :: proc(name: cstring) -> Ns_Id {
	return Ns_Id(rawptr(objc.objc_lookUpClass(name)))
}

#+build linux:default
package skald

import "base:intrinsics"
import "core:c"
import "core:strings"
import "core:time"
import SDL "vendor:sdl3"

// X11's drags (XDND, version 5, as every toolkit speaks it), on a connection of
// their own. The press stays SDL's, whose window keeps the pointer until the
// release: this looks where the pointer is and whether the button is down.

@(private = "file")
Display :: distinct rawptr
@(private = "file")
XID :: c.ulong // a window or an atom

@(private)
Drag_X11 :: struct {
	lib:     ^SDL.SharedObject,
	x:       X_Api,
	display: Display,
	window:  XID, // the source, never shown
	atoms:   [Atom]XID,
	types:   [8]XID, // what is offered...
	names:   [8]cstring,
	count:   int,
}

@(private = "file")
X_Api :: struct {
	OpenDisplay:        proc "c" (name: cstring) -> Display,
	CloseDisplay:       proc "c" (d: Display) -> c.int,
	DefaultRootWindow:  proc "c" (d: Display) -> XID,
	CreateSimpleWindow: proc "c" (d: Display, parent: XID, x, y: c.int, w, h, border: c.uint, border_px, px: c.ulong) -> XID,
	InternAtom:         proc "c" (d: Display, name: cstring, only_if_exists: b32) -> XID,
	ChangeProperty:     proc "c" (d: Display, w, property, type: XID, format, mode: c.int, data: rawptr, count: c.int) -> c.int,
	GetWindowProperty:  proc "c" (d: Display, w, property: XID, offset, length: c.long, del: b32, type: XID, actual: ^XID, format: ^c.int, count, after: ^c.ulong, data: ^[^]u8) -> c.int,
	SetSelectionOwner:  proc "c" (d: Display, selection, owner: XID, time: c.ulong) -> c.int,
	SendEvent:          proc "c" (d: Display, w: XID, propagate: b32, mask: c.long, e: ^X_Event) -> c.int,
	QueryPointer:       proc "c" (d: Display, w: XID, root, child: ^XID, root_x, root_y, x, y: ^c.int, mask: ^c.uint) -> b32,
	Pending:            proc "c" (d: Display) -> c.int,
	NextEvent:          proc "c" (d: Display, e: ^X_Event) -> c.int,
	Flush:              proc "c" (d: Display) -> c.int,
	Free:               proc "c" (data: rawptr) -> c.int,
	SetErrorHandler:    proc "c" (handler: X_Error_Handler) -> X_Error_Handler,
	MaxRequestSize:     proc "c" (d: Display) -> c.long,
	ExtendedMaxRequestSize: proc "c" (d: Display) -> c.long,
}

@(private = "file")
X_Error_Handler :: #type proc "c" (d: Display, e: rawptr) -> c.int

@(private = "file")
Atom :: enum {
	XdndAware,
	XdndProxy,
	XdndEnter,
	XdndPosition,
	XdndStatus,
	XdndLeave,
	XdndDrop,
	XdndFinished,
	XdndSelection,
	XdndTypeList,
	XdndActionCopy,
	TARGETS,
	ATOM,
}

@(private = "file")
X_Event :: struct #raw_union {
	type:      c.int,
	client:    struct {type: c.int, serial: c.ulong, sent: b32, display: Display, window, message: XID, format: c.int, data: [5]c.long},
	request:   struct {type: c.int, serial: c.ulong, sent: b32, display: Display, owner, requestor, selection, target, property: XID, time: c.ulong},
	selection: struct {type: c.int, serial: c.ulong, sent: b32, display: Display, requestor, selection, target, property: XID, time: c.ulong},
	pad:       [24]c.long,
}

@(private = "file")
CLIENT_MESSAGE :: 33
@(private = "file")
SELECTION_REQUEST :: 30
@(private = "file")
SELECTION_NOTIFY :: 31
@(private = "file")
BUTTON1_MASK :: 1 << 8

// Xlib has one handler for the errors of every connection: a window dragged over
// that goes meanwhile makes one here, which must not end the app.
@(private = "file")
others_errors: X_Error_Handler
@(private = "file")
our_displays: [16]Display // atomic: of the drags going on (each window can have one)

@(private = "file")
on_error :: proc "c" (d: Display, e: rawptr) -> c.int {
	for &o in our_displays do if d == intrinsics.atomic_load(&o) do return 0
	if others_errors == nil do return 0
	return others_errors(d, e)
}

@(private)
x11_drag_begin :: proc(ui: ^UI, drag: ^Drag_Window) -> string {
	d := &drag.x11
	d.lib = SDL.LoadObject("libX11.so.6")
	if d.lib == nil do return "no libX11"
	api := ([^]rawptr)(&d.x)
	names := [?]cstring{"XOpenDisplay", "XCloseDisplay", "XDefaultRootWindow", "XCreateSimpleWindow", "XInternAtom", "XChangeProperty", "XGetWindowProperty", "XSetSelectionOwner", "XSendEvent", "XQueryPointer", "XPending", "XNextEvent", "XFlush", "XFree", "XSetErrorHandler", "XMaxRequestSize", "XExtendedMaxRequestSize"}
	#assert(size_of(X_Api) == len(names) * size_of(rawptr))
	for name, k in names {
		api[k] = rawptr(SDL.LoadFunction(d.lib, name))
		if api[k] == nil do return "an unknown libX11"
	}
	d.display = d.x.OpenDisplay(nil)
	if d.display == nil {
		x11_drag_end(drag)
		return "cannot connect to the X server"
	}
	for &o in our_displays do if _, free := intrinsics.atomic_compare_exchange_strong(&o, nil, d.display); free do break
	if was := d.x.SetErrorHandler(on_error); was != on_error do others_errors = was
	d.window = d.x.CreateSimpleWindow(d.display, d.x.DefaultRootWindow(d.display), -10, -10, 1, 1, 0, 0, 0)
	for &a, k in d.atoms do a = d.x.InternAtom(d.display, strings.clone_to_cstring(ATOM_NAMES[k], context.temp_allocator), false)
	types := drag_types(&drag.data)
	d.count = min(len(types), len(d.types))
	for t, k in types[:d.count] do d.types[k], d.names[k] = d.x.InternAtom(d.display, t, false), t
	d.x.ChangeProperty(d.display, d.window, d.atoms[.XdndTypeList], d.atoms[.ATOM], 32, 0, &d.types, c.int(d.count))
	d.x.SetSelectionOwner(d.display, d.atoms[.XdndSelection], d.window, 0)
	d.x.Flush(d.display)
	return ""
}

@(private = "file")
ATOM_NAMES := [Atom]string {
	.XdndAware = "XdndAware", .XdndProxy = "XdndProxy", .XdndEnter = "XdndEnter", .XdndPosition = "XdndPosition", .XdndStatus = "XdndStatus",
	.XdndLeave = "XdndLeave", .XdndDrop = "XdndDrop", .XdndFinished = "XdndFinished", .XdndSelection = "XdndSelection", .XdndTypeList = "XdndTypeList",
	.XdndActionCopy = "XdndActionCopy", .TARGETS = "TARGETS", .ATOM = "ATOM",
}

@(private = "file")
Target :: struct {
	window:  XID, // that takes drops (0: none)
	to:      XID, // ...and the one its messages go to (its proxy)
	version: XID, // of XDND
}

@(private)
x11_drag_run :: proc(drag: ^Drag_Window) {
	d := &drag.x11
	over: Target
	accepts, waiting: bool // the target would take it; its answer to the last position is still to come
	at := [2]c.int{-1, -1}
	dropped_at: time.Tick
	dropping := false
	for !intrinsics.atomic_load(&drag.over) {
		free_all(context.temp_allocator)
		for d.x.Pending(d.display) > 0 {
			e: X_Event
			d.x.NextEvent(d.display, &e)
			switch e.type {
			case SELECTION_REQUEST:
				answer(drag, &e)
			case CLIENT_MESSAGE:
				if XID(e.client.data[0]) != over.window do break
				if e.client.message == d.atoms[.XdndStatus] {
					accepts, waiting = e.client.data[1] & 1 != 0, false
				} else if e.client.message == d.atoms[.XdndFinished] && dropping {
					// (Since version 5 it says whether it took it.)
					drag.dropped = over.version < 5 || e.client.data[1] & 1 != 0
					return
				}
			}
		}
		if dropping {
			if time.tick_since(dropped_at) > 5 * time.Second do return // it never says
			time.sleep(2 * time.Millisecond)
			continue
		}
		root, child: XID
		now, inner: [2]c.int
		mask: c.uint
		d.x.QueryPointer(d.display, d.x.DefaultRootWindow(d.display), &root, &child, &now.x, &now.y, &inner.x, &inner.y, &mask)
		if mask & BUTTON1_MASK == 0 {
			// Let go: dropped where it was taken, once the last answer is in.
			if over.window == 0 do return
			if waiting && dropped_at == {} do dropped_at = time.tick_now()
			if waiting && time.tick_since(dropped_at) < time.Second {
				time.sleep(2 * time.Millisecond)
				continue
			}
			if !accepts {
				send(d, over, .XdndLeave, {})
				return
			}
			send(d, over, .XdndDrop, {})
			dropping, dropped_at = true, time.tick_now()
			continue
		}
		if now != at {
			t := target_at(d, child)
			if t != over {
				if over.window != 0 do send(d, over, .XdndLeave, {})
				over, accepts, waiting = t, false, false
				if t.window != 0 {
					first: [3]c.long
					for k in 0 ..< min(d.count, 3) do first[k] = c.long(d.types[k])
					send(d, t, .XdndEnter, {5 << 24 | (1 if d.count > 3 else 0), first[0], first[1], first[2]})
				}
			}
			if over.window != 0 && !waiting {
				send(d, over, .XdndPosition, {0, c.long(now.x) << 16 | c.long(now.y), 0, c.long(d.atoms[.XdndActionCopy])})
				waiting = true
				at = now
			}
			if over.window == 0 do at = now
		}
		time.sleep(8 * time.Millisecond)
	}
}

// The window under the pointer that takes drops, from the root's child `child` down.
@(private = "file")
target_at :: proc(d: ^Drag_X11, child: XID) -> Target {
	w := child
	if w == 0 do w = d.x.DefaultRootWindow(d.display) // (a desktop that shows files may take them there)
	for _ in 0 ..< 32 {
		if w == 0 do break
		if proxy := property(d, w, .XdndProxy); proxy != 0 {
			if v := property(d, proxy, .XdndAware); v != 0 do return {w, proxy, v}
		}
		if v := property(d, w, .XdndAware); v != 0 do return {w, w, v}
		root, inner: XID
		p, q: [2]c.int
		mask: c.uint
		if !d.x.QueryPointer(d.display, w, &root, &inner, &p.x, &p.y, &q.x, &q.y, &mask) do break
		w = inner
	}
	return {}
}

// The first value of a window's property, 0 for none.
@(private = "file")
property :: proc(d: ^Drag_X11, w: XID, name: Atom) -> XID {
	type: XID
	format: c.int
	count, after: c.ulong
	data: [^]u8
	if d.x.GetWindowProperty(d.display, w, d.atoms[name], 0, 1, false, 0, &type, &format, &count, &after, &data) != 0 || data == nil do return 0
	defer d.x.Free(data)
	return (^c.ulong)(data)^ if count > 0 && format == 32 else 0
}

@(private = "file")
send :: proc(d: ^Drag_X11, t: Target, message: Atom, data: [4]c.long) {
	e: X_Event
	e.client = {type = CLIENT_MESSAGE, display = d.display, window = t.window, message = d.atoms[message], format = 32, data = {c.long(d.window), data[0], data[1], data[2], data[3]}}
	d.x.SendEvent(d.display, t.to, false, 0, &e)
	d.x.Flush(d.display)
}

// The place dropped on (or dragged over) asks for the data in one of its forms.
@(private = "file")
answer :: proc(drag: ^Drag_Window, e: ^X_Event) {
	d := &drag.x11
	r := e.request
	property := r.property if r.property != 0 else r.target
	given := false
	if r.target == d.atoms[.TARGETS] {
		d.x.ChangeProperty(d.display, r.requestor, property, d.atoms[.ATOM], 32, 0, &d.types, c.int(d.count))
		given = true
	}
	for k in 0 ..< d.count do if d.types[k] == r.target {
		bytes, ok := drag_bytes(&drag.data, string(d.names[k]))
		// (In one piece: servers take 16 MB; larger ones are not given.)
		most := max(d.x.ExtendedMaxRequestSize(d.display), d.x.MaxRequestSize(d.display)) * 4 - 64
		if !ok || len(bytes) > int(most) do break
		d.x.ChangeProperty(d.display, r.requestor, property, r.target, 8, 0, raw_data(bytes), c.int(len(bytes)))
		given = true
		break
	}
	reply: X_Event
	reply.selection = {type = SELECTION_NOTIFY, display = d.display, requestor = r.requestor, selection = r.selection, target = r.target, property = property if given else 0, time = r.time}
	d.x.SendEvent(d.display, r.requestor, false, 0, &reply)
	d.x.Flush(d.display)
}

@(private)
x11_drag_end :: proc(drag: ^Drag_Window) {
	d := &drag.x11
	if d.display != nil {
		d.x.CloseDisplay(d.display)
		for &o in our_displays do intrinsics.atomic_compare_exchange_strong(&o, d.display, nil)
	}
	if d.lib != nil do SDL.UnloadObject(d.lib) // (SDL has it loaded: `on_error` of ours stays the handler, and passes on)
	d^ = {}
}

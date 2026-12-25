#+build linux:default
package skald

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:sys/linux"
import SDL "vendor:sdl3"

// Wayland's drags: a data source with what is dragged, started on the press's
// implicit grab, whose serial comes with the pointer's button event. SDL has a
// wl_pointer of its own and does not tell the serial, so this makes another on
// the same seat, with an event queue of its own (as window_shm_linux.odin).
//
// Its data device is the client's newest, the only one some compositors (GNOME's,
// Weston) tell of a drag over the client's own windows: so those drops are taken
// here, with the data at hand, and SDL's events of the same drag are left out.

@(private)
Drag_Wayland :: struct {
	tried, ready: bool,
	lib:          ^SDL.SharedObject,
	wl:           Wl_Api,
	display:      rawptr,
	queue:        rawptr,
	compositor:   rawptr,
	shm:          rawptr,
	seat:         rawptr,
	pointer:      rawptr,
	manager:      rawptr,
	serial:       u32, // of the last press of the left button
	down:         bool, // it still is
	again:        bool, // it went down once more while a drag was not over yet: at the place dropped on
	source:       rawptr,
	device:       rawptr,
	offers:       [dynamic]rawptr, // what the drag offers the app's own windows, on this queue: SDL has its own
	surface:      rawptr, // atomic: the window of the app it is over
	at:           [2]i32, // atomic: ...and where, 24.8
	own_drop:     bool,   // it was dropped there
	icon:         rawptr, // wl_surface
	icon_buffer:  rawptr,
}

@(private = "file")
listeners := struct {
	registry: [2]rawptr,
	seat:     [2]rawptr,
	pointer:  [5]rawptr,
	source:   [6]rawptr,
	device:   [6]rawptr,
	callback: [1]rawptr,
} {
	registry = {rawptr(on_global), rawptr(on_nothing)},
	seat     = {rawptr(on_capabilities), rawptr(on_nothing)},
	pointer  = {rawptr(on_nothing), rawptr(on_nothing), rawptr(on_nothing), rawptr(on_button), rawptr(on_nothing)},
	source   = {rawptr(on_nothing), rawptr(on_send), rawptr(on_cancelled), rawptr(on_nothing), rawptr(on_finished), rawptr(on_nothing)},
	device   = {rawptr(on_offer), rawptr(on_enter), rawptr(on_leave), rawptr(on_motion), rawptr(on_drop), rawptr(on_nothing)},
	callback = {rawptr(on_woken)},
}

@(private = "file")
request :: proc "contextless" (d: ^Drag_Wayland, proxy: rawptr, opcode: u32, args: []Wl_Arg, makes: ^Wl_Interface = nil, version: u32 = 0, destroys := false) -> rawptr {
	return d.wl.proxy_marshal_array_flags(proxy, opcode, makes, version if version != 0 else d.wl.proxy_get_version(proxy), 1 if destroys else 0, raw_data(args))
}

// (Events with fewer or more arguments than these: the C calling convention does
// not mind.)
@(private = "file")
on_nothing :: proc "c" (data, proxy: rawptr) {}

@(private = "file")
on_global :: proc "c" (data, registry: rawptr, name: u32, interface: cstring, version: u32) {
	d := &(^Drag_Window)(data).wl
	bind :: proc "contextless" (d: ^Drag_Wayland, registry: rawptr, name: u32, interface: cstring, version: u32, makes: ^Wl_Interface) -> rawptr {
		return request(d, registry, 0, {{u = name}, {s = interface}, {u = version}, {}}, makes, version)
	}
	switch interface {
	case "wl_compositor":          if d.compositor == nil do d.compositor = bind(d, registry, name, interface, min(version, 4), d.wl.compositor_interface)
	case "wl_shm":                 if d.shm == nil do d.shm = bind(d, registry, name, interface, 1, d.wl.shm_interface)
	case "wl_seat":                if d.seat == nil do d.seat = bind(d, registry, name, interface, 1, d.wl.seat_interface)
	case "wl_data_device_manager": if d.manager == nil && version >= 3 do d.manager = bind(d, registry, name, interface, 3, d.wl.data_device_manager_interface)
	}
}

@(private = "file")
on_button :: proc "c" (data, pointer: rawptr, serial, time, button, state: u32) {
	LEFT :: 0x110
	if button != LEFT do return
	d := &(^Drag_Window)(data).wl
	d.down = state == 1
	if d.down && d.source != nil do d.again = true
	if d.down do d.serial = serial
	// (A drag has the button for itself. The compositor did not begin this one,
	// some without a word: the button was up by then.)
	else if d.source != nil && !d.again do intrinsics.atomic_store(&(^Drag_Window)(data).over, true)
}

// A seat has a pointer while a mouse is there; asking for one before ends the app.
@(private = "file")
on_capabilities :: proc "c" (data, seat: rawptr, has: u32) {
	POINTER :: 1
	d := &(^Drag_Window)(data).wl
	if has & POINTER != 0 && d.pointer == nil {
		d.pointer = request(d, seat, 0, {{}}, d.wl.pointer_interface)
		d.wl.proxy_add_listener(d.pointer, raw_data(listeners.pointer[:]), data)
	} else if has & POINTER == 0 && d.pointer != nil {
		d.wl.proxy_destroy(d.pointer)
		d.pointer, d.down = nil, false
	}
}

@(private = "file")
on_offer :: proc "c" (data, device, offer: rawptr) {
	context = runtime.default_context()
	append(&(^Drag_Window)(data).wl.offers, offer)
}

@(private = "file")
on_enter :: proc "c" (data, device: rawptr, serial: u32, surface: rawptr, x, y: i32, offer: rawptr) {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	d := &(^Drag_Window)(data).wl
	if offer != nil do for type in drag_types(&(^Drag_Window)(data).data)[:1] {
		request(d, offer, 0, {{u = serial}, {s = type}}) // accept
		request(d, offer, 4, {{u = 1}, {u = 1}}) // set_actions: copy
		d.wl.display_flush(d.display)
	}
	over_own(data, surface, x, y)
}

@(private = "file")
on_motion :: proc "c" (data, device: rawptr, time: u32, x, y: i32) {
	over_own(data, intrinsics.atomic_load(&(^Drag_Window)(data).wl.surface), x, y)
}

@(private = "file")
on_leave :: proc "c" (data, device: rawptr) {
	over_own(data, nil, 0, 0)
}

@(private = "file")
over_own :: proc "c" (data, surface: rawptr, x, y: i32) {
	context = runtime.default_context()
	drag := (^Drag_Window)(data)
	if drag.wl.own_drop do return // (it leaves after the drop)
	intrinsics.atomic_store(&drag.wl.at.x, x)
	intrinsics.atomic_store(&drag.wl.at.y, y)
	intrinsics.atomic_store(&drag.wl.surface, surface)
	window_wake(drag.ui.main)
}

@(private = "file")
on_drop :: proc "c" (data, device: rawptr) {
	drag := (^Drag_Window)(data)
	drag.wl.own_drop, drag.dropped = true, true
	intrinsics.atomic_store(&drag.over, true)
}

@(private = "file")
on_send :: proc "c" (data, source: rawptr, type: cstring, fd: i32) {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	defer linux.close(linux.Fd(fd))
	// (Who asks may stop reading; the window can still close then.)
	flags, _ := linux.fcntl_getfl(linux.Fd(fd), .GETFL)
	_ = linux.fcntl_setfl(linux.Fd(fd), .SETFL, flags + {.NONBLOCK})
	bytes, _ := drag_bytes(&(^Drag_Window)(data).data, string(type))
	for len(bytes) > 0 && !intrinsics.atomic_load(&(^Drag_Window)(data).over) {
		n, err := linux.write(linux.Fd(fd), bytes)
		if err == .EAGAIN {
			polled := [1]linux.Poll_Fd{{fd = linux.Fd(fd), events = {.OUT}}}
			_, _ = linux.poll(polled[:], 100)
			continue
		}
		if err == .EINTR do continue
		if err != nil || n <= 0 do return
		bytes = bytes[n:]
	}
}

@(private = "file")
on_cancelled :: proc "c" (data, source: rawptr) {
	intrinsics.atomic_store(&(^Drag_Window)(data).over, true)
}

@(private = "file")
on_finished :: proc "c" (data, source: rawptr) {
	d := (^Drag_Window)(data)
	d.dropped = true
	intrinsics.atomic_store(&d.over, true)
}

@(private = "file")
on_woken :: proc "c" (data, callback: rawptr, serial: u32) {
	(^Drag_Window)(data).wl.wl.proxy_destroy(callback)
}

@(private)
wayland_drag_watch :: proc(ui: ^UI) {
	d := &ui.window.os.drag.wl
	if d.tried {
		if d.ready && d.wl.display_dispatch_queue_pending(d.display, d.queue) > 0 do d.wl.display_flush(d.display)
		return
	}
	d.tried = true
	d.lib = SDL.LoadObject("libwayland-client.so.0")
	d.display = SDL.GetPointerProperty(SDL.GetWindowProperties(ui.window.os.handle), SDL.PROP_WINDOW_WAYLAND_DISPLAY_POINTER, nil)
	if d.lib == nil || d.display == nil || !wl_load(d.lib, &d.wl) do return
	d.queue = d.wl.display_create_queue(d.display)
	if d.queue == nil do return
	display := d.wl.proxy_create_wrapper(d.display)
	d.wl.proxy_set_queue(display, d.queue)
	registry := request(d, display, 1, {{}}, d.wl.registry_interface)
	d.wl.proxy_wrapper_destroy(display)
	if registry == nil do return
	d.wl.proxy_add_listener(registry, raw_data(listeners.registry[:]), &ui.window.os.drag)
	d.wl.display_roundtrip_queue(d.display, d.queue)
	d.wl.proxy_destroy(registry)
	if d.seat == nil || d.manager == nil do return
	d.wl.proxy_add_listener(d.seat, raw_data(listeners.seat[:]), &ui.window.os.drag)
	d.wl.display_roundtrip_queue(d.display, d.queue) // (whether it has a pointer)
	d.wl.display_flush(d.display)
	d.ready = true
}

@(private)
wayland_drag_begin :: proc(ui: ^UI, drag: ^Drag_Window) -> string {
	d := &drag.wl
	surface := SDL.GetPointerProperty(SDL.GetWindowProperties(ui.window.os.handle), SDL.PROP_WINDOW_WAYLAND_SURFACE_POINTER, nil)
	if !d.ready || surface == nil do return "the desktop has no dragging between programs"
	d.wl.display_dispatch_queue_pending(d.display, d.queue)
	if d.serial == 0 do return "no press to start from"
	if !d.down do return DRAG_RELEASED
	intrinsics.atomic_store(&d.surface, nil)
	d.again = false
	d.source = request(d, d.manager, 0, {{}}, d.wl.data_source_interface)
	d.wl.proxy_add_listener(d.source, raw_data(listeners.source[:]), drag)
	for type in drag_types(&drag.data) {
		// Files go without a text beside them: SDL (3.4) asks for the text when
		// there is one, and reads it as the list of files.
		if len(drag.data.files) > 0 && type != "text/uri-list" && type != "image/png" do continue
		request(d, d.source, 0, {{s = type}})
	}
	request(d, d.source, 2, {{u = 1}}) // set_actions: copy
	d.device = request(d, d.manager, 1, {{}, {o = d.seat}}, d.wl.data_device_interface)
	d.wl.proxy_add_listener(d.device, raw_data(listeners.device[:]), drag)
	at, size := icon_make(ui, d)
	request(d, d.device, 0, {{o = d.source}, {o = surface}, {o = d.icon}, {u = d.serial}}) // start_drag
	if d.icon != nil {
		request(d, d.icon, 1, {{o = d.icon_buffer}, {i = i32(-at.x)}, {i = i32(-at.y)}}) // attach
		request(d, d.icon, 2, {{}, {}, {i = i32(size.x)}, {i = i32(size.y)}}) // damage
		request(d, d.icon, 6, {}) // commit
	}
	d.wl.display_flush(d.display)
	return ""
}

// The surface that follows the pointer, and where in it (its px) that is.
@(private = "file")
icon_make :: proc(ui: ^UI, d: ^Drag_Wayland) -> (at, size: [2]int) {
	if d.compositor == nil || d.shm == nil do return
	scale := max(math.ceil(ui.window.scale), 1)
	pic, from := drag_picture(ui, scale)
	// (A buffer's sides must be whole multiples of its scale.)
	k := int(scale)
	w, h := pic.w / k * k, pic.h / k * k
	if w == 0 || h == 0 do return
	fd, err := linux.memfd_create("skald-drag", {.CLOEXEC})
	if err != nil do return
	defer linux.close(fd)
	bytes := w * h * 4
	if linux.ftruncate(fd, i64(bytes)) != nil do return
	memory, map_err := linux.mmap(0, uint(bytes), {.READ, .WRITE}, {.SHARED}, fd)
	if map_err != nil do return
	defer linux.munmap(memory, uint(bytes))
	out := ([^][4]u8)(memory)[:w * h]
	for y in 0 ..< h do for x in 0 ..< w {
		p := pic.pixels[y * pic.w + x]
		out[y * w + x] = {p[2], p[1], p[0], p[3]}
	}
	pool := request(d, d.shm, 0, {{}, {i = i32(fd)}, {i = i32(bytes)}}, d.wl.shm_pool_interface)
	d.icon_buffer = request(d, pool, 0, {{}, {}, {i = i32(w)}, {i = i32(h)}, {i = i32(w * 4)}, {u = 0}}, d.wl.buffer_interface) // ARGB8888
	request(d, pool, 1, {}, destroys = true)
	d.icon = request(d, d.compositor, 0, {{}}, d.wl.surface_interface)
	if d.wl.proxy_get_version(d.icon) >= 3 do request(d, d.icon, 8, {{i = i32(k)}}) // set_buffer_scale
	return from / k, {w, h}
}

@(private)
wayland_drag_run :: proc(drag: ^Drag_Window) {
	for !intrinsics.atomic_load(&drag.over) do if drag.wl.wl.display_dispatch_queue(drag.wl.display, drag.wl.queue) < 0 do break
}

// Has the drag's thread look whether it is over.
@(private)
wayland_drag_wake :: proc(drag: ^Drag_Window) {
	d := &drag.wl
	if d.source == nil do return
	display := d.wl.proxy_create_wrapper(d.display)
	d.wl.proxy_set_queue(display, d.queue)
	callback := request(d, display, 0, {{}}, d.wl.callback_interface) // sync
	d.wl.proxy_wrapper_destroy(display)
	d.wl.proxy_add_listener(callback, raw_data(listeners.callback[:]), drag)
	d.wl.display_flush(d.display)
}

@(private)
wayland_drag_end :: proc(drag: ^Drag_Window) {
	d := &drag.wl
	if d.source == nil do return
	for o in d.offers do request(d, o, 2, {}, destroys = true)
	delete(d.offers)
	d.offers = nil
	request(d, d.source, 1, {}, destroys = true)
	request(d, d.device, 2, {}, destroys = true)
	if d.icon != nil do request(d, d.icon, 0, {}, destroys = true)
	if d.icon_buffer != nil do request(d, d.icon_buffer, 0, {}, destroys = true)
	d.source, d.device, d.icon, d.icon_buffer = nil, nil, nil, nil
	d.wl.display_flush(d.display)
}

// What a drag did over the app's own windows since: the pointer goes along, and
// a drop there is made. (On the main thread, in its loop.)
@(private)
wayland_drag_own :: proc(ui: ^UI) {
	drag := &ui.window.os.drag
	d := &drag.wl
	dropped := intrinsics.atomic_load(&drag.over)
	if drag.thread == nil || (dropped && !d.own_drop) do return
	surface := intrinsics.atomic_load(&d.surface)
	if surface == nil && !dropped do return
	at := [2]f32{f32(intrinsics.atomic_load(&d.at.x)), f32(intrinsics.atomic_load(&d.at.y))} / 256
	to: ^UI
	for w in ui.main.windows {
		if is_window_open(w) && SDL.GetPointerProperty(SDL.GetWindowProperties(w.window.os.handle), SDL.PROP_WINDOW_WAYLAND_SURFACE_POINTER, nil) == surface do to = w
	}
	if to != nil do at = window_point(to, at.x, at.y)
	if !dropped {
		if to != nil do pointer_move(to, at)
		return
	}
	// SDL may have been told as well: what it makes of it goes.
	d.wl.display_roundtrip_queue(d.display, d.queue)
	SDL.PumpEvents()
	SDL.FlushEvents(.DROP_FILE, .DROP_POSITION)
	drag_join(drag)
	if to != nil do drag_out_drop_on(to, at, &ui.drag_out)
	drag_out_ended(ui, to != nil)
}

@(private)
wayland_drag_close :: proc(drag: ^Drag_Window) {
	d := &drag.wl
	if d.ready do d.wl.display_roundtrip_queue(d.display, d.queue) // (nothing is still to come: on_woken)
	for p in ([]rawptr{d.pointer, d.seat, d.manager, d.shm, d.compositor}) do if p != nil do d.wl.proxy_destroy(p)
	if d.queue != nil do d.wl.event_queue_destroy(d.queue)
	if d.lib != nil do SDL.UnloadObject(d.lib)
	d^ = {}
}

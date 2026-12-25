#+build linux:default
package skald

import "core:c"
import "core:math/bits"
import "core:sys/linux"
import raster "raster"
import SDL "vendor:sdl3"

// Shows the CPU backend's frames on a Wayland window: shared memory the
// compositor reads. SDL can only do that through OpenGL, whose driver takes
// ten times an app's own memory. The connection and the surface are SDL's;
// what is made here has an event queue of its own, so neither sees the
// other's events. libwayland-client is loaded already, by SDL: its functions
// come from there.

@(private)
Shm_Window :: struct {
	tried:   bool,
	ready:   bool,
	lib:     ^SDL.SharedObject,
	wl:      Wl_Api,
	display: rawptr,
	queue:   rawptr,
	shm:     rawptr, // wl_shm, nil until announced
	events:  [4]rawptr, // the listeners: the registry's two, wl_shm's, a wl_buffer's
	rgbx:    bool,   // the compositor takes the canvas's own byte order
	size:    [2]int, // of the buffers
	buffers: [3]Shm_Buffer, // made as needed: while the compositor reads one, the next frame needs another
}

@(private = "file")
Shm_Buffer :: struct {
	proxy:  rawptr, // wl_buffer, nil until used
	pixels: [][4]u8,
	busy:   bool, // the compositor reads it
	stale:  [4]int, // what differs from the last frame (x0, y0, x1, y1)
}

@(private)
Wl_Interface :: struct {
	name: cstring,
	rest: [4]rawptr, // version, methods and events: opaque here
}

// What is used of libwayland-client; each field is loaded by its name.
@(private)
Wl_Api :: struct {
	display_create_queue:           proc "c" (display: rawptr) -> rawptr,
	event_queue_destroy:            proc "c" (queue: rawptr),
	display_roundtrip_queue:        proc "c" (display, queue: rawptr) -> c.int,
	display_dispatch_queue:         proc "c" (display, queue: rawptr) -> c.int,
	display_dispatch_queue_pending: proc "c" (display, queue: rawptr) -> c.int,
	display_flush:                  proc "c" (display: rawptr) -> c.int,
	proxy_create_wrapper:           proc "c" (proxy: rawptr) -> rawptr,
	proxy_wrapper_destroy:          proc "c" (wrapper: rawptr),
	proxy_set_queue:                proc "c" (proxy, queue: rawptr),
	proxy_add_listener:             proc "c" (proxy: rawptr, listener: [^]rawptr, data: rawptr) -> c.int,
	proxy_marshal_array_flags:      proc "c" (proxy: rawptr, opcode: u32, interface: ^Wl_Interface, version, flags: u32, args: [^]Wl_Arg) -> rawptr,
	proxy_get_version:              proc "c" (proxy: rawptr) -> u32,
	proxy_destroy:                  proc "c" (proxy: rawptr),
	registry_interface:             ^Wl_Interface,
	shm_interface:                  ^Wl_Interface,
	shm_pool_interface:             ^Wl_Interface,
	buffer_interface:               ^Wl_Interface,
	compositor_interface:           ^Wl_Interface,
	surface_interface:              ^Wl_Interface,
	seat_interface:                 ^Wl_Interface,
	pointer_interface:              ^Wl_Interface,
	callback_interface:             ^Wl_Interface,
	data_device_manager_interface:  ^Wl_Interface,
	data_device_interface:          ^Wl_Interface,
	data_source_interface:          ^Wl_Interface,
}

@(private)
Wl_Arg :: struct #raw_union {
	i: i32,
	u: u32,
	s: cstring,
	o: rawptr,
}

@(private = "file")
DESTROY :: 1 // the request ends the object

@(private = "file")
request :: proc "contextless" (s: ^Shm_Window, proxy: rawptr, opcode: u32, args: []Wl_Arg, makes: ^Wl_Interface = nil, version: u32 = 0, flags: u32 = 0) -> rawptr {
	return s.wl.proxy_marshal_array_flags(proxy, opcode, makes, version if version != 0 else s.wl.proxy_get_version(proxy), flags, raw_data(args))
}

// False before libwayland 1.20 (2021).
@(private)
wl_load :: proc(lib: ^SDL.SharedObject, wl: ^Wl_Api) -> bool {
	names := [?]cstring {
		"wl_display_create_queue", "wl_event_queue_destroy", "wl_display_roundtrip_queue", "wl_display_dispatch_queue", "wl_display_dispatch_queue_pending", "wl_display_flush",
		"wl_proxy_create_wrapper", "wl_proxy_wrapper_destroy", "wl_proxy_set_queue", "wl_proxy_add_listener", "wl_proxy_marshal_array_flags",
		"wl_proxy_get_version", "wl_proxy_destroy", "wl_registry_interface", "wl_shm_interface", "wl_shm_pool_interface", "wl_buffer_interface",
		"wl_compositor_interface", "wl_surface_interface", "wl_seat_interface", "wl_pointer_interface", "wl_callback_interface",
		"wl_data_device_manager_interface", "wl_data_device_interface", "wl_data_source_interface",
	}
	#assert(size_of(Wl_Api) == len(names) * size_of(rawptr))
	api := ([^]rawptr)(wl)
	for name, k in names {
		api[k] = rawptr(SDL.LoadFunction(lib, name))
		if api[k] == nil do return false
	}
	return true
}

@(private = "file")
shm_start :: proc(ui: ^UI, s: ^Shm_Window) {
	s.tried = true
	s.lib = SDL.LoadObject("libwayland-client.so.0")
	s.display = SDL.GetPointerProperty(SDL.GetWindowProperties(ui.window.os.handle), SDL.PROP_WINDOW_WAYLAND_DISPLAY_POINTER, nil)
	if s.lib == nil || s.display == nil do return
	if !wl_load(s.lib, &s.wl) do return

	s.queue = s.wl.display_create_queue(s.display)
	if s.queue == nil do return
	display := s.wl.proxy_create_wrapper(s.display) // what it makes is on our queue
	s.wl.proxy_set_queue(display, s.queue)
	registry := request(s, display, 1, {{}}, s.wl.registry_interface)
	s.wl.proxy_wrapper_destroy(display)
	if registry == nil do return
	s.events = {rawptr(shm_global), rawptr(shm_global_gone), rawptr(shm_format), rawptr(shm_released)}
	s.wl.proxy_add_listener(registry, &s.events[0], s)
	s.wl.display_roundtrip_queue(s.display, s.queue)
	if s.shm != nil {
		s.wl.proxy_add_listener(s.shm, &s.events[2], s)
		s.wl.display_roundtrip_queue(s.display, s.queue)
		s.ready = true
	}
	s.wl.proxy_destroy(registry)
}

@(private = "file")
shm_global :: proc "c" (data, registry: rawptr, name: u32, interface: cstring, version: u32) {
	s := (^Shm_Window)(data)
	if s.shm != nil || interface != "wl_shm" do return
	s.shm = request(s, registry, 0, {{u = name}, {s = interface}, {u = 1}, {}}, s.wl.shm_interface, 1)
}

@(private = "file")
shm_global_gone :: proc "c" (data, registry: rawptr, name: u32) {}

@(private = "file")
XBGR8888 :: 0x34324258 // bytes R, G, B, X: the canvas's; optional
@(private = "file")
XRGB8888 :: 1 // bytes B, G, R, X: every compositor has it

@(private = "file")
shm_format :: proc "c" (data, shm: rawptr, format: u32) {
	if format == XBGR8888 do (^Shm_Window)(data).rgbx = true
}

@(private = "file")
shm_released :: proc "c" (data, buffer: rawptr) {
	(^Shm_Buffer)(data).busy = false
}

@(private = "file")
shm_buffer_make :: proc(s: ^Shm_Window, b: ^Shm_Buffer) -> bool {
	stride := s.size.x * 4
	bytes := stride * s.size.y
	if bytes > int(max(i32)) do return false
	fd, err := linux.memfd_create("skald-frame", {.CLOEXEC})
	if err != nil do return false
	defer linux.close(fd) // the mapping and the compositor's copy keep the memory
	if linux.ftruncate(fd, i64(bytes)) != nil do return false
	memory, map_err := linux.mmap(0, uint(bytes), {.READ, .WRITE}, {.SHARED}, fd)
	if map_err != nil do return false
	pool := request(s, s.shm, 0, {{}, {i = i32(fd)}, {i = i32(bytes)}}, s.wl.shm_pool_interface)
	if pool != nil {
		b.proxy = request(s, pool, 0, {{}, {}, {i = i32(s.size.x)}, {i = i32(s.size.y)}, {i = i32(stride)}, {u = XBGR8888 if s.rgbx else XRGB8888}}, s.wl.buffer_interface)
		request(s, pool, 1, {}, flags = DESTROY)
	}
	if b.proxy == nil {
		linux.munmap(memory, uint(bytes))
		return false
	}
	s.wl.proxy_add_listener(b.proxy, &s.events[3], b)
	b.pixels = ([^][4]u8)(memory)[:s.size.x * s.size.y]
	b.stale = {0, 0, s.size.x, s.size.y}
	return true
}

// Destroying a buffer the compositor still reads is fine: it has the memory.
@(private = "file")
shm_buffer_free :: proc(s: ^Shm_Window, b: ^Shm_Buffer) {
	if b.proxy == nil do return
	request(s, b.proxy, 0, {}, flags = DESTROY)
	linux.munmap(raw_data(b.pixels), uint(len(b.pixels) * 4))
	b^ = {}
}

// Puts the rects `parts` (x, y, w, h) of frame `c` on the window. False when
// every buffer is still being read: the caller tries again later. Without
// shared memory (`handled` false) the window is SDL's to draw.
@(private)
shm_blit :: proc(ui: ^UI, c: ^raster.Canvas, parts: [][4]int) -> (shown, handled: bool) {
	s := &ui.window.os.shm
	if !s.tried do shm_start(ui, s)
	surface := SDL.GetPointerProperty(SDL.GetWindowProperties(ui.window.os.handle), SDL.PROP_WINDOW_WAYLAND_SURFACE_POINTER, nil)
	if !s.ready || surface == nil do return false, false

	s.wl.display_dispatch_queue_pending(s.display, s.queue) // buffers given back
	if s.size != {c.w, c.h} {
		for &b in s.buffers do shm_buffer_free(s, &b)
		s.size = {c.w, c.h}
	}
	for &b in s.buffers do for p in parts {
		if b.proxy != nil do b.stale = {min(b.stale[0], p[0]), min(b.stale[1], p[1]), max(b.stale[2], p[0] + p[2]), max(b.stale[3], p[1] + p[3])}
	}
	b: ^Shm_Buffer
	for &free in s.buffers do if free.proxy != nil && !free.busy do b = &free
	if b == nil do for &new in s.buffers do if new.proxy == nil {
		if shm_buffer_make(s, &new) do b = &new
		break
	}
	if b == nil do return false, true

	for y in b.stale[1] ..< b.stale[3] {
		from := c.pixels[y * c.w + b.stale[0]:y * c.w + b.stale[2]]
		to := b.pixels[y * c.w + b.stale[0]:][:len(from)]
		if s.rgbx {
			copy(to, from)
		} else {
			for px, x in from do (^u32)(&to[x])^ = bits.byte_swap(transmute(u32)px) >> 8
		}
	}
	b.stale = {c.w, c.h, 0, 0}
	b.busy = true
	request(s, surface, 1, {{o = b.proxy}, {}, {}}) // attach
	if s.wl.proxy_get_version(surface) >= 4 {
		for p in parts do request(s, surface, 9, {{i = i32(p[0])}, {i = i32(p[1])}, {i = i32(p[2])}, {i = i32(p[3])}}) // damage_buffer
	} else {
		request(s, surface, 2, {{}, {}, {i = max(i32)}, {i = max(i32)}}) // damage
	}
	request(s, surface, 6, {}) // commit
	s.wl.display_flush(s.display)
	return true, true
}

// Before the window goes.
@(private)
shm_close :: proc(ui: ^UI) {
	s := &ui.window.os.shm
	for &b in s.buffers do shm_buffer_free(s, &b)
	if s.shm != nil do s.wl.proxy_destroy(s.shm)
	if s.queue != nil do s.wl.event_queue_destroy(s.queue)
	if s.lib != nil do SDL.UnloadObject(s.lib)
	s^ = {}
}

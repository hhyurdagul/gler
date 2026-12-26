#+build linux:default
package gler

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:math"
import "core:strings"
import "core:time"
import SDL "vendor:sdl3"

// Layer surfaces and their popups on Wayland (shell.odin). SDL makes the
// window without a role and still does its input, scale and buffers; the role
// comes from here (wlr-layer-shell, xdg-shell). SDL's own popups need a parent
// of SDL's making, so these are made here too.
//
// Events come on SDL's queue, on the main thread in the middle of its wait:
// the listeners only note what came and wake the loop, which acts on it
// (shell_told).

@(private)
Shell_Window :: struct {
	link:    Shell_Link, // the main window's: the app's
	surface: rawptr,     // SDL's wl_surface
	layer:   rawptr,     // zwlr_layer_surface_v1
	xdg:     rawptr,     // a popup's xdg_surface
	popup:   rawptr,     // ...and xdg_popup
	size:    [2]i32,     // what the compositor gives it (0: as it likes)
	serial:  u32,        // ...said with
	fresh:   bool,       // ...not acted on yet
	over:    bool,       // the compositor took it off the screen
}

@(private)
Shell_Link :: struct {
	tried:       bool,
	lib:         ^SDL.SharedObject,
	wl:          Wl_Api,
	display:     rawptr,
	queue:       rawptr, // for what is waited for: SDL does not see it meanwhile
	layer_shell: rawptr,
	wm_base:     rawptr,
	seat:        rawptr,
	pointer:     rawptr, // beside SDL's, which does not tell the serial a grab needs
	serial:      u32,    // of the last press
}

@(private = "file")
Wl_Message :: struct {
	name, signature: cstring,
	types:           [^]rawptr,
}

// wl_interface, spelled out.
@(private = "file")
Protocol :: struct {
	name:         cstring,
	version:      c.int,
	method_count: c.int,
	methods:      [^]Wl_Message,
	event_count:  c.int,
	events:       [^]Wl_Message,
}
#assert(size_of(Protocol) == size_of(Wl_Interface))

@(private = "file")
no_types: [8]rawptr // (only events that make objects need them)

@(private = "file")
layer_shell_methods := [?]Wl_Message{{"get_layer_surface", "no?ous", &no_types[0]}, {"destroy", "3", &no_types[0]}}
@(private = "file")
layer_surface_methods := [?]Wl_Message {
	{"set_size", "uu", &no_types[0]},
	{"set_anchor", "u", &no_types[0]},
	{"set_exclusive_zone", "i", &no_types[0]},
	{"set_margin", "iiii", &no_types[0]},
	{"set_keyboard_interactivity", "u", &no_types[0]},
	{"get_popup", "o", &no_types[0]},
	{"ack_configure", "u", &no_types[0]},
	{"destroy", "", &no_types[0]},
}
@(private = "file")
layer_surface_events := [?]Wl_Message{{"configure", "uuu", &no_types[0]}, {"closed", "", &no_types[0]}}
@(private = "file")
wm_base_methods := [?]Wl_Message{{"destroy", "", &no_types[0]}, {"create_positioner", "n", &no_types[0]}, {"get_xdg_surface", "no", &no_types[0]}, {"pong", "u", &no_types[0]}}
@(private = "file")
wm_base_events := [?]Wl_Message{{"ping", "u", &no_types[0]}}
@(private = "file")
positioner_methods := [?]Wl_Message {
	{"destroy", "", &no_types[0]},
	{"set_size", "ii", &no_types[0]},
	{"set_anchor_rect", "iiii", &no_types[0]},
	{"set_anchor", "u", &no_types[0]},
	{"set_gravity", "u", &no_types[0]},
	{"set_constraint_adjustment", "u", &no_types[0]},
	{"set_offset", "ii", &no_types[0]},
}
@(private = "file")
xdg_surface_methods := [?]Wl_Message {
	{"destroy", "", &no_types[0]},
	{"get_toplevel", "n", &no_types[0]},
	{"get_popup", "n?oo", &no_types[0]},
	{"set_window_geometry", "iiii", &no_types[0]},
	{"ack_configure", "u", &no_types[0]},
}
@(private = "file")
xdg_surface_events := [?]Wl_Message{{"configure", "u", &no_types[0]}}
@(private = "file")
popup_methods := [?]Wl_Message{{"destroy", "", &no_types[0]}, {"grab", "ou", &no_types[0]}, {"reposition", "3ou", &no_types[0]}}
@(private = "file")
popup_events := [?]Wl_Message{{"configure", "iiii", &no_types[0]}, {"popup_done", "", &no_types[0]}, {"repositioned", "3u", &no_types[0]}}

@(private = "file")
LAYER_SHELL_VERSION :: 4 // (keyboard on demand)
@(private = "file")
WM_BASE_VERSION :: 3 // (popups that change)

@(private = "file")
layer_shell_interface := Protocol{"zwlr_layer_shell_v1", LAYER_SHELL_VERSION, len(layer_shell_methods), &layer_shell_methods[0], 0, nil}
@(private = "file")
layer_surface_interface := Protocol{"zwlr_layer_surface_v1", LAYER_SHELL_VERSION, len(layer_surface_methods), &layer_surface_methods[0], len(layer_surface_events), &layer_surface_events[0]}
@(private = "file")
wm_base_interface := Protocol{"xdg_wm_base", WM_BASE_VERSION, len(wm_base_methods), &wm_base_methods[0], len(wm_base_events), &wm_base_events[0]}
@(private = "file")
positioner_interface := Protocol{"xdg_positioner", WM_BASE_VERSION, len(positioner_methods), &positioner_methods[0], 0, nil}
@(private = "file")
xdg_surface_interface := Protocol{"xdg_surface", WM_BASE_VERSION, len(xdg_surface_methods), &xdg_surface_methods[0], len(xdg_surface_events), &xdg_surface_events[0]}
@(private = "file")
popup_interface := Protocol{"xdg_popup", WM_BASE_VERSION, len(popup_methods), &popup_methods[0], len(popup_events), &popup_events[0]}

@(private = "file")
listeners := struct {
	registry:    [2]rawptr,
	wm_base:     [1]rawptr,
	seat:        [1]rawptr,
	pointer:     [5]rawptr,
	layer:       [2]rawptr,
	xdg_surface: [1]rawptr,
	popup:       [3]rawptr,
} {
	registry    = {rawptr(on_global), rawptr(on_nothing)},
	wm_base     = {rawptr(on_ping)},
	seat        = {rawptr(on_capabilities)},
	pointer     = {rawptr(on_nothing), rawptr(on_nothing), rawptr(on_nothing), rawptr(on_button), rawptr(on_nothing)},
	layer       = {rawptr(on_layer_configure), rawptr(on_over)},
	xdg_surface = {rawptr(on_xdg_configure)},
	popup       = {rawptr(on_popup_configure), rawptr(on_over), rawptr(on_nothing)},
}

@(private = "file")
request :: proc "contextless" (l: ^Shell_Link, proxy: rawptr, opcode: u32, args: []Wl_Arg, makes: ^Protocol = nil, destroys := false) -> rawptr {
	return l.wl.proxy_marshal_array_flags(proxy, opcode, (^Wl_Interface)(makes), l.wl.proxy_get_version(proxy), 1 if destroys else 0, raw_data(args))
}

@(private = "file")
commit :: proc "contextless" (l: ^Shell_Link, surface: rawptr) {
	request(l, surface, 6, {})
}

// (Events with more arguments than these: the C calling convention does not mind.)
@(private = "file")
on_nothing :: proc "c" (data, proxy: rawptr) {}

@(private = "file")
on_global :: proc "c" (data, registry: rawptr, name: u32, interface: cstring, version: u32) {
	l := (^Shell_Link)(data)
	bind :: proc "contextless" (l: ^Shell_Link, registry: rawptr, name: u32, interface: cstring, version: u32, makes: ^Wl_Interface) -> rawptr {
		args := [?]Wl_Arg{{u = name}, {s = interface}, {u = version}, {}}
		return l.wl.proxy_marshal_array_flags(registry, 0, makes, version, 0, &args[0])
	}
	switch interface {
	case "zwlr_layer_shell_v1": if l.layer_shell == nil do l.layer_shell = bind(l, registry, name, interface, min(version, LAYER_SHELL_VERSION), (^Wl_Interface)(&layer_shell_interface))
	case "xdg_wm_base":         if l.wm_base == nil do l.wm_base = bind(l, registry, name, interface, min(version, WM_BASE_VERSION), (^Wl_Interface)(&wm_base_interface))
	case "wl_seat":             if l.seat == nil do l.seat = bind(l, registry, name, interface, 1, l.wl.seat_interface)
	}
}

@(private = "file")
on_ping :: proc "c" (data, wm_base: rawptr, serial: u32) {
	request((^Shell_Link)(data), wm_base, 3, {{u = serial}}) // pong
}

@(private = "file")
on_capabilities :: proc "c" (data, seat: rawptr, has: u32) {
	POINTER :: 1
	l := (^Shell_Link)(data)
	if has & POINTER != 0 && l.pointer == nil {
		args := [1]Wl_Arg{}
		l.pointer = l.wl.proxy_marshal_array_flags(seat, 0, l.wl.pointer_interface, 1, 0, &args[0])
		l.wl.proxy_add_listener(l.pointer, &listeners.pointer[0], data)
	} else if has & POINTER == 0 && l.pointer != nil {
		l.wl.proxy_destroy(l.pointer)
		l.pointer, l.serial = nil, 0
	}
}

@(private = "file")
on_button :: proc "c" (data, pointer: rawptr, serial, ms, button, state: u32) {
	if state == 1 do (^Shell_Link)(data).serial = serial
}

@(private = "file")
on_layer_configure :: proc "c" (data, layer: rawptr, serial, w, h: u32) {
	ui := (^UI)(data)
	ui.window.os.shell.size = {i32(w), i32(h)}
	configured(ui, serial)
}

@(private = "file")
on_popup_configure :: proc "c" (data, popup: rawptr, x, y, w, h: i32) {
	(^UI)(data).window.os.shell.size = {w, h} // (it counts with its xdg_surface's)
}

@(private = "file")
on_xdg_configure :: proc "c" (data, xdg: rawptr, serial: u32) {
	configured((^UI)(data), serial)
}

@(private = "file")
configured :: proc "contextless" (ui: ^UI, serial: u32) {
	s := &ui.window.os.shell
	s.serial, s.fresh = serial, true
	window_wake(ui.main)
}

@(private = "file")
on_over :: proc "c" (data, proxy: rawptr) {
	ui := (^UI)(data)
	ui.window.os.shell.over = true
	window_wake(ui.main)
}

@(private = "file")
link_open :: proc(l: ^Shell_Link, handle: ^SDL.Window) {
	if l.tried do return
	l.tried = true
	l.lib = SDL.LoadObject("libwayland-client.so.0")
	l.display = SDL.GetPointerProperty(SDL.GetWindowProperties(handle), SDL.PROP_WINDOW_WAYLAND_DISPLAY_POINTER, nil)
	if l.lib == nil || l.display == nil || !wl_load(l.lib, &l.wl) do return
	l.queue = l.wl.display_create_queue(l.display)
	if l.queue == nil do return
	display := l.wl.proxy_create_wrapper(l.display) // what it makes is on our queue
	l.wl.proxy_set_queue(display, l.queue)
	args := [1]Wl_Arg{}
	registry := l.wl.proxy_marshal_array_flags(display, 1, l.wl.registry_interface, l.wl.proxy_get_version(display), 0, &args[0])
	l.wl.proxy_wrapper_destroy(display)
	if registry == nil do return
	l.wl.proxy_add_listener(registry, &listeners.registry[0], l)
	l.wl.display_roundtrip_queue(l.display, l.queue)
	l.wl.proxy_destroy(registry)
	if l.seat != nil {
		l.wl.proxy_add_listener(l.seat, &listeners.seat[0], l)
		l.wl.display_roundtrip_queue(l.display, l.queue)
		to_sdl(l, l.seat)
		if l.pointer != nil do to_sdl(l, l.pointer)
	}
	if l.wm_base != nil {
		l.wl.proxy_add_listener(l.wm_base, &listeners.wm_base[0], l)
		to_sdl(l, l.wm_base)
	}
}

// From now on `proxy`'s events come with SDL's; those that came already are
// told now.
@(private = "file")
to_sdl :: proc(l: ^Shell_Link, proxy: rawptr) {
	l.wl.proxy_set_queue(proxy, nil)
	l.wl.display_dispatch_queue_pending(l.display, l.queue)
}

// Gives the window, which SDL made without a role, the one `Config.shell`
// says, and the size the compositor has for it. An error string when there is
// none.
@(private)
shell_open :: proc(ui: ^UI) -> string {
	s := &ui.window.os.shell
	l := &ui.main.window.os.shell.link
	handle := ui.window.os.handle
	if SDL.GetCurrentVideoDriver() != "wayland" do return "a shell surface needs a Wayland compositor"
	link_open(l, handle)
	s.surface = SDL.GetPointerProperty(SDL.GetWindowProperties(handle), SDL.PROP_WINDOW_WAYLAND_SURFACE_POINTER, nil)
	if s.surface == nil do return "SDL has no Wayland surface for the window"
	_ = SDL.ShowWindow(handle) // (for SDL: such a window is on the screen once it has a frame)
	ui.window.os.shown = true
	switch what in ui.config.shell {
	case Layer_Surface:
		if l.layer_shell == nil do return "the compositor has no layer shell (zwlr_layer_shell_v1)"
		LAYERS := [Shell_Layer]u32{.Top = 2, .Overlay = 3, .Bottom = 1, .Background = 0}
		namespace := strings.clone_to_cstring(what.namespace if what.namespace != "" else "gler", context.temp_allocator)
		s.layer = request(l, l.layer_shell, 0, {{}, {o = s.surface}, {}, {u = LAYERS[what.layer]}, {s = namespace}}, &layer_surface_interface)
		l.wl.proxy_add_listener(s.layer, &listeners.layer[0], ui)
		m := what.margin
		request(l, s.layer, 1, {{u = transmute(u32)what.edges}})
		request(l, s.layer, 3, {{i = i32(m[0])}, {i = i32(m[1])}, {i = i32(m[2])}, {i = i32(m[3])}})
		keyboard := what.keyboard
		if keyboard == .On_Demand && l.wl.proxy_get_version(s.layer) < 4 do keyboard = .None
		request(l, s.layer, 4, {{u = u32(keyboard)}})
		layer_size(l, s, what, ui.config.size, ui.size)
	case Popup_Surface:
		if ui.opener == nil do return "a popup needs a window that opens it (open_window)"
		if l.wm_base == nil do return "the compositor has no popups (xdg_wm_base)"
		o := &ui.opener.window.os
		parent := o.shell.xdg
		if parent == nil && o.shell.layer == nil {
			parent = SDL.GetPointerProperty(SDL.GetWindowProperties(o.handle), SDL.PROP_WINDOW_WAYLAND_XDG_SURFACE_POINTER, nil)
			if parent == nil do return "the window that opens the popup is not on the screen"
		}
		wm_base := l.wl.proxy_create_wrapper(l.wm_base)
		l.wl.proxy_set_queue(wm_base, l.queue)
		s.xdg = request(l, wm_base, 2, {{}, {o = s.surface}}, &xdg_surface_interface)
		l.wl.proxy_wrapper_destroy(wm_base)
		l.wl.proxy_add_listener(s.xdg, &listeners.xdg_surface[0], ui)
		at := positioner(ui, what, ui.size)
		s.popup = request(l, s.xdg, 2, {{}, {o = parent}, {o = at}}, &popup_interface)
		request(l, at, 0, {}, destroys = true)
		l.wl.proxy_add_listener(s.popup, &listeners.popup[0], ui)
		if o.shell.layer != nil do request(l, o.shell.layer, 5, {{o = s.popup}})
		if what.grab && l.serial != 0 do request(l, s.popup, 1, {{o = l.seat}, {u = l.serial}})
	}
	commit(l, s.surface)
	for began := time.tick_now(); !s.fresh && !s.over; {
		if l.wl.display_roundtrip_queue(l.display, l.queue) < 0 do return "the compositor refused the shell surface"
		if time.tick_since(began) > 2 * time.Second do return "the compositor gave the shell surface no size"
	}
	for proxy in ([?]rawptr{s.layer, s.xdg, s.popup}) do if proxy != nil do to_sdl(l, proxy)
	shell_told(ui)
	return ""
}

// Asks for `size` px (an axis at 0: from edge to edge, where it is held to
// both; else `size` as the UI has it, `now`), and the space it reserves.
@(private = "file")
layer_size :: proc(l: ^Shell_Link, s: ^Shell_Window, what: Layer_Surface, size, now: [2]f32) {
	e := what.edges
	w := 0 if size.x <= 0 && {.Left, .Right} <= e else math.ceil(now.x)
	h := 0 if size.y <= 0 && {.Top, .Bottom} <= e else math.ceil(now.y)
	request(l, s.layer, 0, {{u = u32(w)}, {u = u32(h)}})
	zone: i32
	switch what.space {
	case .Avoid:
	case .Ignore: zone = -1
	case .Reserve:
		one_y, one_x := (.Top in e) != (.Bottom in e), (.Left in e) != (.Right in e)
		if one_y && !one_x do zone = i32(h)
		else if one_x && !one_y do zone = i32(w)
	}
	request(l, s.layer, 2, {{i = zone}})
}

// Where the popup of `size` goes.
@(private = "file")
positioner :: proc(ui: ^UI, what: Popup_Surface, size: [2]f32) -> rawptr {
	l := &ui.main.window.os.shell.link
	p := request(l, l.wm_base, 1, {{}}, &positioner_interface)
	request(l, p, 1, {{i = max(i32(math.ceil(size.x)), 1)}, {i = max(i32(math.ceil(size.y)), 1)}})
	// The anchor must be inside the opener.
	o := ui.opener.size
	x0, y0 := clamp(what.anchor.x, 0, max(o.x - 1, 0)), clamp(what.anchor.y, 0, max(o.y - 1, 0))
	x1, y1 := clamp(what.anchor.x + what.anchor.w, x0 + 1, max(o.x, x0 + 1)), clamp(what.anchor.y + what.anchor.h, y0 + 1, max(o.y, y0 + 1))
	request(l, p, 2, {{i = i32(x0)}, {i = i32(y0)}, {i = max(i32(x1) - i32(x0), 1)}, {i = max(i32(y1) - i32(y0), 1)}})
	// The anchor's corner or side, and which way the popup goes from it.
	PLACES := [Popup_Side][Popup_Align][2]u32 {
		.Below = {.Center = {2, 2}, .Start = {6, 8}, .End = {8, 6}},
		.Above = {.Center = {1, 1}, .Start = {5, 7}, .End = {7, 5}},
		.Left  = {.Center = {3, 3}, .Start = {5, 6}, .End = {6, 5}},
		.Right = {.Center = {4, 4}, .Start = {7, 8}, .End = {8, 7}},
	}
	place := PLACES[what.side][what.align]
	request(l, p, 3, {{u = place[0]}})
	request(l, p, 4, {{u = place[1]}})
	SLIDE_X, SLIDE_Y, FLIP_X, FLIP_Y :: 1, 2, 4, 8
	gap := i32(what.gap)
	offset: [2]i32
	switch what.side {
	case .Below: offset.y = gap
	case .Above: offset.y = -gap
	case .Left:  offset.x = -gap
	case .Right: offset.x = gap
	}
	request(l, p, 5, {{u = SLIDE_X | FLIP_Y if offset.x == 0 && (what.side == .Below || what.side == .Above) else SLIDE_Y | FLIP_X}})
	request(l, p, 6, {{i = offset.x}, {i = offset.y}})
	return p
}

// Acts on what the compositor said of the window since: its size, or that it
// is gone (the app hears of it, and close_settle closes it).
@(private)
shell_told :: proc(ui: ^UI) {
	s := &ui.window.os.shell
	l := &ui.main.window.os.shell.link
	if s.fresh {
		s.fresh = false
		if s.layer != nil do request(l, s.layer, 6, {{u = s.serial}})
		else do request(l, s.xdg, 4, {{u = s.serial}})
		size := [2]i32{s.size.x if s.size.x > 0 else i32(math.ceil(ui.size.x)), s.size.y if s.size.y > 0 else i32(math.ceil(ui.size.y))}
		_ = SDL.SetWindowSize(ui.window.os.handle, size.x, size.y)
	}
	if s.over && !ui.window.dismissed {
		ui.window.dismissed = true
		close_request(ui)
	}
}

// Asks the compositor for another size; it answers with the one it gives.
// False for a window that is none of these.
@(private)
shell_resize :: proc(ui: ^UI, size: [2]f32) -> bool {
	s := &ui.window.os.shell
	l := &ui.main.window.os.shell.link
	switch what in ui.config.shell {
	case Layer_Surface:
		layer_size(l, s, what, size, size)
		commit(l, s.surface)
	case Popup_Surface:
		if l.wl.proxy_get_version(s.popup) < 3 do return true // (it stays as it is)
		at := positioner(ui, what, size)
		request(l, s.popup, 2, {{o = at}, {}})
		request(l, at, 0, {}, destroys = true)
	case:
		return false
	}
	l.wl.display_flush(l.display)
	return true
}

// Before SDL's window goes: its role does first.
@(private)
shell_close :: proc(ui: ^UI) {
	s := &ui.window.os.shell
	l := &ui.main.window.os.shell.link
	if s.popup != nil do request(l, s.popup, 0, {}, destroys = true)
	if s.xdg != nil do request(l, s.xdg, 0, {}, destroys = true)
	if s.layer != nil do request(l, s.layer, 7, {}, destroys = true)
	s.popup, s.xdg, s.layer = nil, nil, nil
	if ui.main != ui do return
	for proxy in ([?]rawptr{l.pointer, l.seat, l.wm_base, l.layer_shell}) do if proxy != nil do l.wl.proxy_destroy(proxy)
	if l.queue != nil do l.wl.event_queue_destroy(l.queue)
	if l.lib != nil do SDL.UnloadObject(l.lib)
	l^ = {}
}

@(require, private = "file")
_ :: runtime.Context
@(require, private = "file")
_ :: fmt.tprintf

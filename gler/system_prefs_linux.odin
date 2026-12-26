#+build linux:default
package gler

import "base:intrinsics"
import "base:runtime"
import "core:thread"
import SDL "vendor:sdl3"

// What the user set for every app besides the theme, which SDL reads the same
// way: from the desktop's portal, over the session bus with the system's own
// D-Bus library (SDL has loaded it already). A desktop without the portal, or
// one that does not know a setting, has no preference. The portal takes its time
// (70 ms on a busy machine: longer than an app does to start), so a thread asks.

@(private = "file")
System_Prefs :: bit_field u32 {
	known:          bool | 1,
	reduced_motion: bool | 1,
	contrast:       bool | 1,
}

@(private = "file")
answer: System_Prefs // atomic: what the thread found, until the windows have it

@(private = "file")
Dbus_Iter :: struct #align(8) {
	opaque: [128]u8, // (libdbus's DBusMessageIter has 72)
}

@(private = "file")
Bus_Api :: struct {
	bus_get_private:                        proc "c" (type: i32, error: rawptr) -> rawptr,
	connection_set_exit_on_disconnect:      proc "c" (conn: rawptr, exit: b32),
	connection_close:                       proc "c" (conn: rawptr),
	connection_unref:                       proc "c" (conn: rawptr),
	connection_send_with_reply_and_block:   proc "c" (conn, message: rawptr, ms: i32, error: rawptr) -> rawptr,
	message_new_method_call:                proc "c" (dest, path, iface, method: cstring) -> rawptr,
	message_unref:                          proc "c" (message: rawptr),
	message_iter_init_append:               proc "c" (message: rawptr, iter: ^Dbus_Iter),
	message_iter_append_basic:              proc "c" (iter: ^Dbus_Iter, type: i32, value: rawptr) -> b32,
	message_iter_init:                      proc "c" (message: rawptr, iter: ^Dbus_Iter) -> b32,
	message_iter_get_arg_type:              proc "c" (iter: ^Dbus_Iter) -> i32,
	message_iter_recurse:                   proc "c" (iter, into: ^Dbus_Iter),
	message_iter_get_basic:                 proc "c" (iter: ^Dbus_Iter, value: rawptr),
}

@(private)
system_prefs :: proc(ui: ^UI, p: ^Media_Prefs) {
	if ui != ui.main do return // (its answer is for all: system_prefs_take)
	if driver := SDL.GetCurrentVideoDriver(); driver != "wayland" && driver != "x11" do return // (a test's window is on no desktop)
	context.allocator = runtime.default_allocator() // (the thread may outlive the app's)
	thread.create_and_start_with_poly_data(ui.window.os.wake_event, proc(wake: u32) {
		found := ask_portal()
		found.known = true
		intrinsics.atomic_store((^u32)(&answer), u32(found))
		// (Not window_wake: the window may be gone by now.)
		e: SDL.Event
		e.type = SDL.EventType(wake)
		_ = SDL.PushEvent(&e)
	}, self_cleanup = true)
}

// The windows' loop was woken: takes the answer, if that is why.
@(private)
system_prefs_take :: proc(main: ^UI) {
	found := System_Prefs(intrinsics.atomic_exchange((^u32)(&answer), 0))
	if !found.known do return
	for w in main.windows {
		w.media_system.reduced_motion = found.reduced_motion
		w.media_system.contrast = .More if found.contrast else .No_Preference
		media_sync(w)
	}
}

@(private = "file")
ask_portal :: proc() -> (found: System_Prefs) {
	names := [?]cstring {
		"dbus_bus_get_private", "dbus_connection_set_exit_on_disconnect", "dbus_connection_close", "dbus_connection_unref", "dbus_connection_send_with_reply_and_block",
		"dbus_message_new_method_call", "dbus_message_unref", "dbus_message_iter_init_append", "dbus_message_iter_append_basic",
		"dbus_message_iter_init", "dbus_message_iter_get_arg_type", "dbus_message_iter_recurse", "dbus_message_iter_get_basic",
	}
	#assert(size_of(Bus_Api) == len(names) * size_of(rawptr))
	lib := SDL.LoadObject("libdbus-1.so.3")
	if lib == nil do return
	defer SDL.UnloadObject(lib)
	bus: Bus_Api
	for name, k in names {
		([^]rawptr)(&bus)[k] = rawptr(SDL.LoadFunction(lib, name))
		if ([^]rawptr)(&bus)[k] == nil do return
	}
	conn := bus.bus_get_private(0, nil) // the session's
	if conn == nil do return
	defer {
		bus.connection_close(conn)
		bus.connection_unref(conn)
	}
	bus.connection_set_exit_on_disconnect(conn, false)

	if v, ok := setting(&bus, conn, "org.freedesktop.appearance", "contrast"); ok do found.contrast = v == 1
	if v, ok := setting(&bus, conn, "org.freedesktop.appearance", "reduced-motion"); ok {
		found.reduced_motion = v == 1
	} else if v, ok = setting(&bus, conn, "org.gnome.desktop.interface", "enable-animations"); ok {
		found.reduced_motion = v == 0
	}
	return
}

// A number or a yes or no of the portal's settings.
@(private = "file")
setting :: proc(bus: ^Bus_Api, conn: rawptr, space, key: cstring) -> (value: u32, ok: bool) {
	STRING, UINT32, BOOLEAN, VARIANT :: 's', 'u', 'b', 'v'
	ask := bus.message_new_method_call("org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop", "org.freedesktop.portal.Settings", "Read")
	if ask == nil do return
	defer bus.message_unref(ask)
	args: Dbus_Iter
	bus.message_iter_init_append(ask, &args)
	space, key := space, key
	bus.message_iter_append_basic(&args, STRING, &space)
	bus.message_iter_append_basic(&args, STRING, &key)
	reply := bus.connection_send_with_reply_and_block(conn, ask, 5000, nil)
	if reply == nil do return
	defer bus.message_unref(reply)
	at, inside: Dbus_Iter
	if !bus.message_iter_init(reply, &at) do return
	for bus.message_iter_get_arg_type(&at) == VARIANT { // (one in another)
		bus.message_iter_recurse(&at, &inside)
		at = inside
	}
	if type := bus.message_iter_get_arg_type(&at); type != UINT32 && type != BOOLEAN do return
	bus.message_iter_get_basic(&at, &value)
	return value, true
}

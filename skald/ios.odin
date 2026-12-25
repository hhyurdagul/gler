#+build darwin:iphone, darwin:iphonesimulator
package skald

import "base:intrinsics"
import "base:runtime"
import "core:c"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"
import SDL "vendor:sdl3"

// iPhones and iPads: UIKit runs an app's loop, SDL's delegate in it starts the
// app's `main` (the executable begins at `skald_start`, tools/ios.sh says so to
// the linker), and SDL's events come out of that loop. The rest is the Mac's.

@(require)
foreign import "system:UIKit.framework"

@(export, link_name = "skald_start")
skald_start :: proc "c" (argc: c.int, argv: [^]cstring) -> c.int {
	// (What Odin's own `main` does, which nothing calls here.)
	return SDL.RunApp(argc, argv, proc "c" (argc: c.int, argv: [^]cstring) -> c.int {
		runtime.args__ = argv[:argc]
		context = runtime.default_context()
		#force_no_inline runtime._startup_runtime()
		intrinsics.__entry_point()
		#force_no_inline runtime._cleanup_runtime()
		return 0
	}, nil)
}

@(private = "file")
Id :: ^NS.Object

@(private = "file")
Phone :: struct {
	keyboard: f64, // points at the screen's bottom under the on-screen keyboard
	event:    u32, // what wakes the window when that changes
	watching: bool,
	icons:    NS.Integer, // UIStatusBarStyle
}
@(private = "file")
phone: Phone // (UIKit's, on the main thread)

// The px of a window's bottom under the keyboard; `event` is pushed when that
// changes.
@(private)
window_keyboard :: proc(event: u32, density: f32) -> i32 {
	phone.event = event
	if !phone.watching {
		phone.watching = true
		class := objc.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), "SkaldKeyboard", 0)
		objc.class_addMethod(class, objc.sel_registerName("frame:"), objc.IMP(rawptr(keyboard_frame)), "v@:@")
		objc.objc_registerClassPair(class)
		watcher := intrinsics.objc_send(Id, Id(objc.class_createInstance(class, 0)), "init") // for the app's life
		center := intrinsics.objc_send(Id, named("NSNotificationCenter"), "defaultCenter")
		intrinsics.objc_send(nil, center, "addObserver:selector:name:object:", watcher, objc.sel_registerName("frame:"), NS.AT("UIKeyboardWillChangeFrameNotification"), Id(nil))
	}
	return i32(phone.keyboard * f64(density))
}

@(private = "file")
keyboard_frame :: proc "c" (self: Id, cmd: NS.SEL, note: Id) {
	info := intrinsics.objc_send(Id, note, "userInfo")
	value := intrinsics.objc_send(Id, info, "objectForKey:", NS.AT("UIKeyboardFrameEndUserInfoKey"))
	if value == nil do return
	frame := intrinsics.objc_send(NS.Rect, value, "CGRectValue")
	screen := intrinsics.objc_send(NS.Rect, intrinsics.objc_send(Id, named("UIScreen"), "mainScreen"), "bounds")
	// (Closed, it is below the screen.)
	phone.keyboard = max(f64(screen.size.height - frame.origin.y), 0)
	e: SDL.Event
	e.type = SDL.EventType(phone.event)
	_ = SDL.PushEvent(&e)
}

// The status bar lies on the app's own background, `under`: its text is dark on
// a light one. (SDL's view controller is asked for it, and gets the answer.)
@(private)
window_bars :: proc(ui: ^UI, under: [4]u8) {
	DARK, LIGHT :: 3, 1
	icons: NS.Integer = DARK if 299 * int(under.r) + 587 * int(under.g) + 114 * int(under.b) > 128_000 else LIGHT
	if icons == phone.icons do return
	first := phone.icons == 0
	phone.icons = icons
	window := Id(SDL.GetPointerProperty(SDL.GetWindowProperties(ui.window.os.handle), SDL.PROP_WINDOW_UIKIT_WINDOW_POINTER, nil))
	if window == nil do return
	controller := intrinsics.objc_send(Id, window, "rootViewController")
	if controller == nil do return
	if first do objc.class_addMethod(intrinsics.objc_send(NS.Class, controller, "class"), objc.sel_registerName("preferredStatusBarStyle"), objc.IMP(rawptr(status_style)), "q@:")
	intrinsics.objc_send(nil, controller, "setNeedsStatusBarAppearanceUpdate")
}

@(private = "file")
status_style :: proc "c" (self: Id, cmd: NS.SEL) -> NS.Integer {
	return phone.icons
}

@(private = "file")
named :: proc "contextless" (class: cstring) -> Id {
	return Id(rawptr(objc.objc_lookUpClass(class)))
}

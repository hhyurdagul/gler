#+build darwin:iphone, darwin:iphonesimulator
package gler

import "base:intrinsics"
import "base:runtime"
import "core:c"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"
import SDL "vendor:sdl3"

// iPhones and iPads: UIKit runs an app's loop, SDL's delegate in it starts the
// app's `main` (the executable begins at `gler_start`: tools/ios.sh), and SDL's
// events come out of that loop. The rest is the Mac's.

@(require)
foreign import "system:UIKit.framework"

@(export, link_name = "gler_start")
gler_start :: proc "c" (argc: c.int, argv: [^]cstring) -> c.int {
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
	window:   Id,  // the app's UIWindow
	keyboard: f64, // points at its bottom under the on-screen keyboard
	event:    u32, // what wakes the window when that changes
	watching: bool,
	icons:    NS.Integer, // UIStatusBarStyle
}
@(private = "file")
phone: Phone // (UIKit's, on the main thread)

// The px of a window's bottom under the keyboard; `event` is pushed when that
// changes.
@(private)
window_keyboard :: proc(ui: ^UI, event: u32, density: f32) -> i32 {
	phone.event = event
	phone.window = ui_window(ui)
	if !phone.watching {
		phone.watching = true
		class := objc.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), "GlerKeyboard", 0)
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
	// (The app's window may not reach the screen's bottom, and an iPad's keyboard
	// float over it: only one that lies at the window's bottom takes room.)
	if phone.window == nil do return
	frame = intrinsics.objc_send(NS.Rect, phone.window, "convertRect:fromWindow:", frame, Id(nil))
	bounds := intrinsics.objc_send(NS.Rect, phone.window, "bounds")
	docked := frame.origin.y + frame.size.height >= bounds.size.height && frame.origin.y < bounds.size.height
	phone.keyboard = f64(bounds.size.height - frame.origin.y) if docked && frame.size.height > 0 else 0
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
	window := ui_window(ui)
	if window == nil do return
	controller := intrinsics.objc_send(Id, window, "rootViewController")
	if controller == nil do return
	if first do objc.class_addMethod(intrinsics.objc_send(NS.Class, controller, "class"), objc.sel_registerName("preferredStatusBarStyle"), objc.IMP(rawptr(status_style)), "q@:")
	intrinsics.objc_send(nil, controller, "setNeedsStatusBarAppearanceUpdate")
}

// What SDL's text input has no name for, of the keyboard on the screen. (SDL
// types into a hidden UITextField of its view controller's.)
@(private)
window_keyboard_kind :: proc(ui: ^UI, purpose: Input_Purpose) {
	kind: NS.Integer // UIKeyboardType
	#partial switch purpose {
	case .Url:    kind = 3
	case .Phone:  kind = 5
	case .Search: kind = 10
	case: return
	}
	controller := intrinsics.objc_send(Id, ui_window(ui), "rootViewController")
	field := intrinsics.objc_send(Id, controller, "valueForKey:", NS.AT("textField"))
	intrinsics.objc_send(nil, field, "setKeyboardType:", kind)
	intrinsics.objc_send(nil, field, "reloadInputViews")
}

@(private = "file")
ui_window :: proc(ui: ^UI) -> Id {
	return Id(SDL.GetPointerProperty(SDL.GetWindowProperties(ui.window.os.handle), SDL.PROP_WINDOW_UIKIT_WINDOW_POINTER, nil))
}

@(private = "file")
status_style :: proc "c" (self: Id, cmd: NS.SEL) -> NS.Integer {
	return phone.icons
}

@(private = "file")
named :: proc "contextless" (class: cstring) -> Id {
	return Id(rawptr(objc.objc_lookUpClass(class)))
}

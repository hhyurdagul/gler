#+build linux:android
package gler

import "base:intrinsics"
import "base:runtime"
import "core:c"
import "core:fmt"
@(require) import "core:hash"
import "core:os"
import "core:strings"
import "core:sys/android"
import "core:sys/posix"
import SDL "vendor:sdl3"
import raster "raster"

// Android: an app is a library that SDL's activity loads (android/, a subclass
// of it with what SDL does not say). Its screen is the app's one window, whose
// surface comes and goes with the foreground (window_suspend).

// SDL's activity calls this on a thread of its own once there is a screen to
// draw on: the app's `main` runs there. What it prints goes to the log
// (`adb logcat -s gler`).
@(export, link_name = "SDL_main")
sdl_main :: proc "c" (argc: i32, argv: [^]cstring) -> i32 {
	context = runtime.default_context()
	android.redirect_stdio_to_logcat("gler")
	// (`argv` is the library and the intent's own; the runtime has the package.)
	if argc > 1 {
		args := make([]cstring, argc) // for the app's life
		args[0] = argv[0]
		if was, ok := runtime.args__.([]cstring); ok && len(was) > 0 do args[0] = was[0]
		for k in 1 ..< int(argc) do args[k] = strings.clone_to_cstring(string(argv[k]))
		runtime.args__ = args
		os.args = make([]string, argc) // (made when the library was loaded, from the runtime's)
		for a, k in args do os.args[k] = string(a)
	}
	// A home for the app's files, its own directory, as every other system has
	// one; what programs find their data and caches by starts from it.
	if home := SDL.GetAndroidInternalStoragePath(); home != nil {
		_ = os.set_env("HOME", string(home))
		_ = os.set_working_directory(string(home))
	}
	if cache := SDL.GetAndroidCachePath(); cache != nil {
		_ = os.set_env("TMPDIR", string(cache))
		_ = os.set_env("XDG_CACHE_HOME", string(cache))
	}
	intrinsics.__entry_point()
	return 0
}

// The px at the window's left, top, right and bottom that the system keeps: its
// bars, the camera, the on-screen keyboard. Atomic.
@(private = "file")
edges: [4]i32
@(private = "file")
edges_event: u32 // atomic: the event that wakes the window when they change

// (On the activity's thread.)
@(export, link_name = "Java_org_gler_GlerActivity_nativeEdges")
android_edges :: proc "c" (env: ^android.JNIEnv, class: android.jclass, left, top, right, bottom: i32) {
	changed := false
	for px, k in ([4]i32{left, top, right, bottom}) do changed |= intrinsics.atomic_exchange(&edges[k], px) != px
	e: SDL.Event
	e.type = SDL.EventType(intrinsics.atomic_load(&edges_event))
	if changed && u32(e.type) != 0 do _ = SDL.PushEvent(&e)
}

@(private)
window_edges :: proc(event: u32) -> (out: [4]i32) {
	intrinsics.atomic_store(&edges_event, event)
	for &px, k in out do px = intrinsics.atomic_load(&edges[k])
	return
}

// The system's bars lie on the app's own background, `under`: their icons are
// dark on a light one.
@(private)
window_bars :: proc(ui: ^UI, under: [4]u8) {
	dark := 299 * int(under.r) + 587 * int(under.g) + 114 * int(under.b) > 128_000
	if w := &ui.window.os; w.bars == (.Dark if dark else .Light) do return
	else do w.bars = .Dark if dark else .Light
	activity_call("setDarkIcons", "(Z)V", {z = android.jboolean(1 if dark else 0)})
}

// Calls a procedure of the app's activity (GlerActivity.java) that returns
// nothing.
@(private)
activity_call :: proc(name, signature: cstring, arg := android.jvalue{}) {
	env := (^android.JNIEnv)(SDL.GetAndroidJNIEnv())
	activity := android.jobject(SDL.GetAndroidActivity())
	if env == nil || activity == nil do return
	class := env.GetObjectClass(env, activity)
	defer env.DeleteLocalRef(env, android.jobject(class))
	defer env.DeleteLocalRef(env, activity)
	if m := env.GetMethodID(env, class, name, signature); m != nil {
		arg := arg
		env.CallVoidMethodA(env, activity, m, &arg)
	} else {
		env.ExceptionClear(env) // (an app's own activity without it)
	}
}

// What the user set for every app besides the theme: Settings, Accessibility,
// "Remove animations".
@(private)
system_prefs :: proc(ui: ^UI, p: ^Media_Prefs) {
	env := (^android.JNIEnv)(SDL.GetAndroidJNIEnv())
	if env == nil do return
	animator := env.FindClass(env, "android/animation/ValueAnimator")
	if animator == nil do return
	defer env.DeleteLocalRef(env, android.jobject(animator))
	enabled := env.GetStaticMethodID(env, animator, "areAnimatorsEnabled", "()Z")
	none: android.jvalue
	p.reduced_motion = env.CallStaticBooleanMethodA(env, animator, enabled, &none) == 0
}

// The control socket of an app built to be tried (PHONE_CONTROL). Other programs
// of the phone cannot reach a file of the app's, so it listens on an abstract
// name, which adb forwards to the computer (docs/ANDROID.md); who connects is
// checked as everywhere (`peer_is_me`).
@(private)
android_control_open :: proc(ui: ^UI, name: string) -> bool {
	addr: posix.sockaddr_un
	if len(name) + 1 > len(addr.sun_path) do return false
	addr.sun_family = .UNIX
	for k in 0 ..< len(name) do addr.sun_path[k + 1] = c.char(name[k]) // (after a zero: no file)
	fd := socket_open()
	size := posix.socklen_t(int(offset_of(posix.sockaddr_un, sun_path)) + 1 + len(name))
	if fd == NO_SOCKET || posix.bind(fd, (^posix.sockaddr)(&addr), size) != .OK || !socket_listen(fd, 64) {
		fmt.eprintfln("gler: cannot listen on @%s: %s", name, socket_error_text(socket_error()))
		if fd != NO_SOCKET do socket_close(fd)
		return false
	}
	s := &ui.control
	s^ = {active = true, fd = fd, lock = {-1}, path = clone(name, ui.allocator), clients = make([dynamic]Client, ui.allocator)}
	fmt.printfln("gler: adb forward localfilesystem:PATH localabstract:%s, then ctl --control PATH", name)
	return true
}

// A file the user picked (`pick_files`) has an address
// (content://...), not a path: the program it is from hands it over.
@(private)
android_read :: proc(name: string, allocator: runtime.Allocator) -> ([]byte, string) {
	size: uint
	data := SDL.LoadFile(strings.clone_to_cstring(name, context.temp_allocator), &size)
	if data == nil do return nil, fmt.tprintf("cannot read %s: %s", name, SDL.GetError())
	defer SDL.free(data)
	return clone_slice(([^]byte)(data)[:size], allocator), ""
}

@(private)
android_write :: proc(name: string, data: []byte) -> string {
	if !SDL.SaveFile(strings.clone_to_cstring(name, context.temp_allocator), raw_data(data), len(data)) do return fmt.tprintf("cannot write %s: %s", name, SDL.GetError())
	return ""
}

// Puts `parts` (x, y, w, h in px) of the CPU backend's frame `c` on the window, in
// the system's own buffer (SDL would do it through its renderer and OpenGL ES).
// False when that cannot be done now.
@(private)
android_blit :: proc(ui: ^UI, c: ^raster.Canvas, parts: [][4]int) -> bool {
	w := &ui.window
	window := (^android.ANativeWindow)(SDL.GetPointerProperty(SDL.GetWindowProperties(w.os.handle), SDL.PROP_WINDOW_ANDROID_WINDOW_POINTER, nil))
	if window == nil do return false // (in the background)
	at := [2]int{int(w.place.x), int(w.place.y)}
	size := [2]int{int(w.surface_size.x), int(w.surface_size.y)}
	margin := [4]u8{w.gpu.margin.r, w.gpu.margin.g, w.gpu.margin.b, 255}
	drawn := &w.os.drawn
	dirty := android.ARect{0, 0, i32(size.x), i32(size.y)}
	if drawn^ == {window, w.surface_size, w.place, margin} {
		dirty = {max(i32), max(i32), 0, 0}
		for r in parts {
			dirty.left, dirty.top = min(dirty.left, i32(r[0] + at.x)), min(dirty.top, i32(r[1] + at.y))
			dirty.right, dirty.bottom = max(dirty.right, i32(r[0] + r[2] + at.x)), max(dirty.bottom, i32(r[1] + r[3] + at.y))
		}
	} else {
		android.ANativeWindow_setBuffersGeometry(window, i32(size.x), i32(size.y), .R8G8B8X8_UNORM)
	}
	drawn^ = {}
	buffer: android.ANativeWindow_Buffer
	if android.ANativeWindow_lock(window, &buffer, &dirty) != 0 do return false
	defer android.ANativeWindow_unlockAndPost(window)
	// (The system may ask for more than changed: the buffer's own past.)
	x0, x1 := max(int(dirty.left), 0), min(int(dirty.right), int(buffer.width))
	out := ([^][4]u8)(buffer.bits)
	for y in max(int(dirty.top), 0) ..< min(int(dirty.bottom), int(buffer.height)) {
		row := out[y * int(buffer.stride):][:buffer.width]
		from, to := x1, x1 // what the frame has of it
		if y >= at.y && y < at.y + c.h do from, to = clamp(at.x, x0, x1), clamp(at.x + c.w, x0, x1)
		for &p in row[x0:from] do p = margin
		if to > from do copy(row[from:to], c.pixels[(y - at.y) * c.w + from - at.x:])
		for &p in row[to:x1] do p = margin
	}
	drawn^ = {window, w.surface_size, w.place, margin}
	return true
}

// What the driver made of the GPU's pipelines, kept in the app's cache from one
// start to the next: Android's drivers do not, and compile them anew every time
// (nix/wgpu-hal-pipelines.rs, in the wgpu-native that flake.nix builds). The file
// is a hash of the data, which a driver trusts, then the data; the driver itself
// tells whether it is its own.

when GLER_WGPU_SPIRV {
	foreign import pipelines_lib "system:c"
	foreign pipelines_lib {
		@(private = "file")
		gler_pipelines_load :: proc "c" (data: rawptr, len: uint) ---
		@(private = "file")
		gler_pipelines_save :: proc "c" (out: rawptr, room: uint) -> uint ---
	}
	@(private = "file")
	pipelines_kept: uint // the length of what the file has

	@(private = "file")
	pipelines_file :: proc() -> string {
		return strings.concatenate({os.get_env("TMPDIR", context.temp_allocator), "/gler-pipelines"}, context.temp_allocator)
	}
}

// Before the first pipeline is made.
@(private)
pipelines_load :: proc() {
	when GLER_WGPU_SPIRV {
		data, _ := os.read_entire_file(pipelines_file(), context.temp_allocator)
		if len(data) > 8 && (^u64)(raw_data(data))^ == hash.fnv64a(data[8:]) {
			pipelines_kept = len(data) - 8
			gler_pipelines_load(&data[8], pipelines_kept)
		} else {
			gler_pipelines_load(nil, 0)
		}
	}
}

// When the app leaves the screen: it may never come back.
@(private)
pipelines_save :: proc() {
	when GLER_WGPU_SPIRV {
		n := gler_pipelines_save(nil, 0)
		if n == 0 || n == pipelines_kept do return
		data := make([]u8, 8 + n, context.temp_allocator)
		n = gler_pipelines_save(&data[8], n)
		if n > len(data) - 8 do return // (another was made just now)
		data = data[:8 + n]
		(^u64)(raw_data(data))^ = hash.fnv64a(data[8:])
		// (Under another name first: the app may be ended at any time.)
		name := pipelines_file()
		new := strings.concatenate({name, ".new"}, context.temp_allocator)
		if os.write_entire_file(new, data) == nil && os.rename(new, name) == nil do pipelines_kept = n
	}
}

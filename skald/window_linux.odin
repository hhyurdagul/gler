#+build linux:default
package skald

import "core:os"
import "core:strings"
import "core:sys/linux"
import "core:sys/posix"
import SDL "vendor:sdl3"

// On a Wayland compositor without server-side decorations (niri, GNOME,
// weston) SDL manages every window through libdecor, a borderless one too,
// and libdecor loads a plugin to draw window frames while SDL starts: GTK
// when it may (110-140 ms here, and its dispatch can wait forever for the
// first configure: see window_open), else Cairo (25-30 ms: Pango and
// fontconfig come with it). A borderless window never shows a frame, so for
// it libdecor is pointed at a place without plugins and runs its built-in
// one that draws nothing (5 ms, no library loaded). With `titlebar = .System`
// it keeps its plugins: the frame is wanted.
//
// libdecor finds the place in the environment only. Changing the environment
// is unsafe while another thread may read it (gpu_linux.odin), so it is
// changed only while the process has one thread (SDL's own threads, started
// while SDL starts, read SDL's copy of the environment, not the process's),
// and only when the user set no plugin directory: it is unset again right
// after SDL started, which restores it exactly.
//
// Without plugins, libdecor says so on stderr ("Couldn't open plugin
// directory: Not a directory", "No plugins found, falling back on no
// decorations"): expected here, and noise in an app's output. So while SDL
// starts, stderr goes to a memory file, and afterwards everything else
// written there (SDL's and libwayland's errors, a WAYLAND_DEBUG trace) goes
// on to stderr.

@(private = "file")
PLUGIN_DIR :: "LIBDECOR_PLUGIN_DIR"

@(private)
Decor_Setup :: struct {
	plugin_dir: bool,     // PLUGIN_DIR was set here: unset it again
	stderr:     posix.FD, // the real stderr while it goes to `held`, else -1
	held:       posix.FD, // what is written to stderr meanwhile
}

// Call before SDL.Init; `window_decor_end` right after it.
@(private)
window_decor_begin :: proc(borderless: bool) -> Decor_Setup {
	d := Decor_Setup{stderr = -1, held = -1}
	if !borderless do return d
	if _, wayland := os.lookup_env("WAYLAND_DISPLAY", context.temp_allocator); !wayland do return d
	// A user's own plugin directory stays (and its plugins are used).
	if _, set := os.lookup_env(PLUGIN_DIR, context.temp_allocator); set do return d
	if !only_thread() do return d
	if os.set_env(PLUGIN_DIR, "/dev/null") != nil do return d
	d.plugin_dir = true
	held, err := linux.memfd_create("skald-stderr", {.CLOEXEC})
	if err != nil do return d
	d.held = posix.FD(held)
	d.stderr = posix.FD(posix.fcntl(posix.STDERR_FILENO, .DUPFD_CLOEXEC, 0))
	if d.stderr < 0 || posix.dup2(d.held, posix.STDERR_FILENO) < 0 {
		if d.stderr >= 0 do posix.close(d.stderr)
		posix.close(d.held)
		d.stderr, d.held = -1, -1
	}
	return d
}

@(private)
window_decor_end :: proc(d: Decor_Setup) {
	if d.plugin_dir do os.unset_env(PLUGIN_DIR)
	if d.stderr < 0 do return
	posix.dup2(d.stderr, posix.STDERR_FILENO)
	posix.close(d.stderr)
	defer posix.close(d.held)
	text := make([dynamic]u8, context.temp_allocator)
	buf: [4096]u8
	at: posix.off_t
	for {
		n := posix.pread(d.held, raw_data(buf[:]), len(buf), at)
		if n <= 0 do break
		append(&text, ..buf[:n])
		at += posix.off_t(n)
	}
	rest := strings.builder_make(context.temp_allocator)
	s := string(text[:])
	for line in strings.split_lines_after_iterator(&s) {
		if strings.has_prefix(line, "Couldn't open plugin directory: ") || strings.has_prefix(line, "No plugins found, falling back on no decorations") do continue
		strings.write_string(&rest, line)
	}
	for out := rest.buf[:]; len(out) > 0; {
		n := posix.write(posix.STDERR_FILENO, raw_data(out), len(out))
		if n <= 0 do break
		out = out[n:]
	}
}

// Whether the Wayland compositor is gone: SDL says so by QUIT, once, and then
// spins in a wait without an end, so an app that refused to close would never
// be done, without a window.
@(private)
window_server_gone :: proc(ui: ^UI) -> bool {
	display := SDL.GetPointerProperty(SDL.GetWindowProperties(ui.window.os.handle), SDL.PROP_WINDOW_WAYLAND_DISPLAY_POINTER, nil)
	if display == nil do return false
	lib := SDL.LoadObject("libwayland-client.so.0")
	if lib == nil do return false
	defer SDL.UnloadObject(lib)
	get_error := (proc "c" (display: rawptr) -> i32)(SDL.LoadFunction(lib, "wl_display_get_error"))
	return get_error != nil && get_error(display) != 0
}

#+build linux
package skald

import "core:os"
import "core:sys/posix"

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
// libdecor reports every plugin it could not use on stderr ("Failed to load
// plugin 'libdecor-gtk.so'", "No plugins found, falling back on no
// decorations"): expected here, and noise in an app's output, so stderr is
// closed to it while SDL starts. A failed start is still reported: SDL's
// error is a string the caller prints afterwards. WAYLAND_DEBUG traces also
// go to stderr, so with it set nothing is hidden.

@(private = "file")
PLUGIN_DIR :: "LIBDECOR_PLUGIN_DIR"

@(private)
Decor_Setup :: struct {
	plugin_dir: bool,     // PLUGIN_DIR was set here: unset it again
	stderr:     posix.FD, // the real stderr while it is redirected, else -1
}

// Call before SDL.Init; `window_decor_end` right after it.
@(private)
window_decor_begin :: proc(borderless: bool) -> Decor_Setup {
	d := Decor_Setup{stderr = -1}
	if _, wayland := os.lookup_env("WAYLAND_DISPLAY", context.temp_allocator); !wayland do return d
	if borderless {
		// A user's own plugin directory stays (and its plugins are used).
		if _, set := os.lookup_env(PLUGIN_DIR, context.temp_allocator); !set {
			d.plugin_dir = os.set_env(PLUGIN_DIR, "/dev/null") == nil
		}
	}
	if _, tracing := os.lookup_env("WAYLAND_DEBUG", context.temp_allocator); tracing do return d
	null := posix.open("/dev/null", {.WRONLY, .CLOEXEC})
	if null < 0 do return d
	defer posix.close(null)
	d.stderr = posix.dup(posix.STDERR_FILENO)
	if d.stderr >= 0 && posix.dup2(null, posix.STDERR_FILENO) < 0 {
		posix.close(d.stderr)
		d.stderr = -1
	}
	return d
}

@(private)
window_decor_end :: proc(d: Decor_Setup) {
	if d.stderr >= 0 {
		posix.dup2(d.stderr, posix.STDERR_FILENO)
		posix.close(d.stderr)
	}
	if d.plugin_dir do os.unset_env(PLUGIN_DIR)
}

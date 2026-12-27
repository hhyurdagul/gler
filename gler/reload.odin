package gler

import "base:runtime"
import "core:fmt"
import "core:time"

// Stylesheet hot reload. In debug builds, a stylesheet added by name next to
// the source file that adds it (`add_stylesheet(ui, "todo.css", STYLE)` in
// examples/todo/main.odin → examples/todo/todo.css) is watched while the app
// runs with a window or headless; saving the file replaces the sheet in
// place, and so does one saved since the program was built. Release builds and
// runs without a loop (`run FILE`, tests) only use the embedded source.

GLER_HOT_RELOAD :: #config(GLER_HOT_RELOAD, ODIN_DEBUG)
@(private)
RELOAD_POLL_MS :: 250

@(private)
Watched_Sheet :: struct {
	name:     string, // owned
	path:     string, // owned
	modified: time.Time,
	size:     i64,
}

// Starts watching `path` for sheet `name`, added with `source` (replacing an
// earlier watch).
@(private)
watch_sheet :: proc(ui: ^UI, name, path, source: string) {
	modified, size, ok := sys_stat(path)
	if !ok do return
	if built, known := sys_program_modified(); known && time.diff(built, modified) > 0 {
		// Saved since the build: what the program carries is old, and the first check reads the file.
		data, err := sys_read_file(path, context.temp_allocator)
		if err == "" && string(data) != source do modified = {}
	}
	unwatch_sheet(ui, name)
	append(&ui.watched, Watched_Sheet{clone(name, ui.allocator), clone(path, ui.allocator), modified, size})
}

@(private)
unwatch_sheet :: proc(ui: ^UI, name: string) {
	for w, k in ui.watched {
		if w.name != name do continue
		delete(w.name, ui.allocator)
		delete(w.path, ui.allocator)
		ordered_remove(&ui.watched, k)
		return
	}
}

@(private)
watch_destroy :: proc(ui: ^UI) {
	for w in ui.watched {
		delete(w.name, ui.allocator)
		delete(w.path, ui.allocator)
	}
	delete(ui.watched)
}

// Whether a sheet added from `loc` gets watched, and the file it would be: the
// sheet's name next to the source file, or the name itself when it is an
// absolute path.
@(private)
watch_path :: proc(ui: ^UI, name: string, loc: runtime.Source_Code_Location) -> (string, bool) {
	when !GLER_HOT_RELOAD do return "", false
	if !(is_window_open(ui) || ui.main.config.headless) || loc.file_path == "" do return "", false
	if is_absolute(name) do return name, true
	dir := sys_dir(loc.file_path)
	if dir == "" do return "", false
	return fmt.tprintf("%s/%s", dir, name), true
}

// Every RELOAD_POLL_MS, from `wait`.
@(private)
reload_poll :: proc(ui: ^UI) {
	if len(ui.watched) == 0 do return
	if time.duration_milliseconds(time.tick_since(ui.reload_checked)) < RELOAD_POLL_MS do return
	reload_stylesheets(ui)
}

// Reloads every watched stylesheet whose file changed since it was read
// (`wait` checks every RELOAD_POLL_MS on its own). Returns true when one was
// reloaded. A file that changes while it is read (an editor saving in place
// truncates it first, then writes) is left for the next check, not loaded
// half written.
reload_stylesheets :: proc(ui: ^UI) -> bool {
	ui.reload_checked = time.tick_now()
	reloaded := false
	for &w in ui.watched {
		modified, size, ok := sys_stat(w.path)
		if !ok do continue // mid-save (renamed away) or deleted: keep the sheet
		if modified == w.modified && size == w.size do continue
		data, rerr := sys_read_file(w.path, context.temp_allocator)
		if rerr != "" do continue
		if after, after_size, still := sys_stat(w.path); !still || after != modified || after_size != size || i64(len(data)) != size do continue
		w.modified, w.size = modified, size
		errs := add_stylesheet_source(ui, w.name, string(data))
		if !ui.config.quiet do fmt.eprintfln("gler: reloaded %s (%d error%s)", w.path, len(errs), "" if len(errs) == 1 else "s")
		reloaded = true
	}
	return reloaded
}

// Milliseconds until the next reload check, -1 when nothing is watched.
@(private)
reload_next_ms :: proc(ui: ^UI) -> i64 {
	if len(ui.watched) == 0 do return -1
	left := RELOAD_POLL_MS - i64(time.duration_milliseconds(time.tick_since(ui.reload_checked)))
	return max(left, 1)
}

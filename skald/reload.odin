package skald

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:time"

// Stylesheet hot reload. In debug builds, a stylesheet added by name next to
// the source file that adds it (`add_stylesheet(ui, "todo.css", STYLE)` in
// examples/todo/main.odin → examples/todo/todo.css) is watched while the app
// runs with a window or headless; saving the file replaces the sheet in
// place. Release builds and runs without a loop (`run FILE`, tests) only
// use the embedded source.

SKALD_HOT_RELOAD :: #config(SKALD_HOT_RELOAD, ODIN_DEBUG)
RELOAD_POLL_MS :: 250

@(private)
Watched_Sheet :: struct {
	name:     string, // owned
	path:     string, // owned
	modified: time.Time,
	size:     i64,
}

// Starts watching `path` for sheet `name` (replacing an earlier watch).
@(private)
watch_sheet :: proc(ui: ^UI, name, path: string) {
	info, err := os.stat(path, context.temp_allocator)
	if err != nil || info.type != .Regular do return
	unwatch_sheet(ui, name)
	append(&ui.watched, Watched_Sheet{clone(name, ui.allocator), clone(path, ui.allocator), info.modification_time, info.size})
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

// Whether a sheet added from `loc` gets watched, and the file it would be.
@(private)
watch_path :: proc(ui: ^UI, name: string, loc: runtime.Source_Code_Location) -> (string, bool) {
	when !SKALD_HOT_RELOAD do return "", false
	if !(window_is_open(ui) || ui.config.headless) || loc.file_path == "" do return "", false
	dir := os.dir(loc.file_path)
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
// reloaded.
reload_stylesheets :: proc(ui: ^UI) -> bool {
	ui.reload_checked = time.tick_now()
	reloaded := false
	for &w in ui.watched {
		info, err := os.stat(w.path, context.temp_allocator)
		if err != nil do continue // mid-save (renamed away) or deleted: keep the sheet
		if info.modification_time == w.modified && info.size == w.size do continue
		data, rerr := os.read_entire_file(w.path, context.temp_allocator)
		if rerr != nil do continue
		w.modified, w.size = info.modification_time, info.size
		errs := add_stylesheet_source(ui, w.name, string(data))
		if !ui.config.quiet do fmt.eprintfln("skald: reloaded %s (%d error%s)", w.path, len(errs), "" if len(errs) == 1 else "s")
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

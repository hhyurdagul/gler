package gler_tests

import "core:fmt"
@(require) import "core:log"
import "core:os"
import "core:testing"
import "core:time"
import "../gler"

// A stylesheet added by name next to the source file that adds it is watched
// (debug builds, apps with a loop) and replaced when the file changes. The
// fixture lives in a temp directory: the call below names a source file there,
// so nothing is written into the source tree.
@(test)
stylesheet_reloads_when_its_file_changes :: proc(t: ^testing.T) {
	when !gler.GLER_HOT_RELOAD {
		log.warn("hot reload is compiled out; this test did NOT run (make test passes -define:GLER_HOT_RELOAD=true)")
		return
	}
	tmp, tmp_err := os.temp_directory(context.temp_allocator)
	testing.expect_value(t, tmp_err, nil)
	dir := fmt.tprintf("%s/gler-reload-%d", tmp, os.get_pid())
	testing.expect_value(t, os.make_directory_all(dir), nil)
	defer os.remove_all(dir)
	name := "reload.css"
	path := fmt.tprintf("%s/%s", dir, name)
	testing.expect_value(t, os.write_entire_file(path, "#box { width: 40px }"), nil)

	sock := fmt.tprintf("%s/ctl.sock", dir)
	ui := gler.create({size = {200, 100}, quiet = true, ignore_args = true, headless = true, control = sock})
	defer gler.destroy(ui)
	source, _ := os.read_entire_file(path, context.temp_allocator)
	gler.add_stylesheet(ui, name, string(source), {file_path = fmt.tprintf("%s/app.odin", dir)})
	gler.mount(ui, gler.col(children = {gler.col(id = "box")}))
	box := gler.find(ui, "box")
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, box).w, 40)

	testing.expect(t, !gler.reload_stylesheets(ui)) // unchanged
	testing.expect_value(t, os.write_entire_file(path, "#box { width: 120px }\n"), nil)
	testing.expect(t, gler.reload_stylesheets(ui))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, box).w, 120)

	// An error keeps the rest of the sheet, like the first load; it is reported.
	testing.expect_value(t, os.write_entire_file(path, "#box { width: 80px; colour: red }\n"), nil)
	testing.expect(t, gler.reload_stylesheets(ui))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, box).w, 80)
	testing.expect_value(t, len(gler.style_errors(ui)), 1)

	// A sheet removed by the app is no longer watched.
	gler.remove_stylesheet(ui, name)
	testing.expect_value(t, os.write_entire_file(path, "#box { width: 10px }"), nil)
	testing.expect(t, !gler.reload_stylesheets(ui))
}

// A sheet whose name is an absolute path is watched at that path (the name
// was joined to the source file's directory: a file that is not there).
@(test)
stylesheet_with_an_absolute_name_reloads_from_that_path :: proc(t: ^testing.T) {
	when !gler.GLER_HOT_RELOAD {
		log.warn("hot reload is compiled out; this test did NOT run (make test passes -define:GLER_HOT_RELOAD=true)")
		return
	}
	tmp, _ := os.temp_directory(context.temp_allocator)
	dir := fmt.tprintf("%s/gler-reload-abs-%d", tmp, os.get_pid())
	testing.expect_value(t, os.make_directory_all(dir), nil)
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/abs.css", dir)
	testing.expect_value(t, os.write_entire_file(path, "#box { width: 40px }"), nil)

	ui := gler.create({size = {200, 100}, quiet = true, ignore_args = true, headless = true, control = fmt.tprintf("%s/ctl.sock", dir)})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, path, "#box { width: 40px }", {file_path = fmt.tprintf("%s/elsewhere/app.odin", dir)})
	gler.mount(ui, gler.col(children = {gler.col(id = "box")}))
	box := gler.find(ui, "box")
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, box).w, 40)
	testing.expect_value(t, os.write_entire_file(path, "#box { width: 120px }\n"), nil)
	testing.expect(t, gler.reload_stylesheets(ui))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, box).w, 120)
}

// A sheet saved after the program was built replaces the one it carries on the
// first check; one that is older than the program is left (a sheet the app
// makes from a file, under the file's name).
@(test)
stylesheet_saved_since_the_build_is_read_at_the_start :: proc(t: ^testing.T) {
	when !gler.GLER_HOT_RELOAD {
		log.warn("hot reload is compiled out; this test did NOT run (make test passes -define:GLER_HOT_RELOAD=true)")
		return
	}
	tmp, _ := os.temp_directory(context.temp_allocator)
	dir := fmt.tprintf("%s/gler-reload-start-%d", tmp, os.get_pid())
	testing.expect_value(t, os.make_directory_all(dir), nil)
	defer os.remove_all(dir)
	for old in ([]bool{false, true}) {
		name := "old.css" if old else "new.css"
		path := fmt.tprintf("%s/%s", dir, name)
		testing.expect_value(t, os.write_entire_file(path, "#box { width: 90px }"), nil)
		if long_ago := time.unix(1_000_000_000, 0); old do testing.expect_value(t, os.change_times(path, long_ago, long_ago), nil)
		ui := gler.create({size = {200, 100}, quiet = true, ignore_args = true, headless = true, control = fmt.tprintf("%s/ctl.sock", dir)})
		defer gler.destroy(ui)
		gler.add_stylesheet(ui, name, "#box { width: 40px }", {file_path = fmt.tprintf("%s/app.odin", dir)})
		box := gler.mount(ui, gler.col(id = "box"))
		testing.expect_value(t, gler.reload_stylesheets(ui), !old)
		testing.expect(t, !gler.reload_stylesheets(ui))
		gler.update(ui)
		testing.expect_value(t, gler.rect(ui, box).w, 40 if old else 90)
	}
}

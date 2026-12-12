package skald_tests

import "core:fmt"
@(require) import "core:log"
import "core:os"
import "core:sys/posix"
import "core:testing"
import sk "../skald"

// A stylesheet added by name next to the source file that adds it is watched
// (debug builds, apps with a loop) and replaced when the file changes. The
// fixture lives in a temp directory: the call below names a source file there,
// so nothing is written into the source tree.
@(test)
stylesheet_reloads_when_its_file_changes :: proc(t: ^testing.T) {
	when !sk.SKALD_HOT_RELOAD {
		log.warn("hot reload is compiled out; this test did NOT run (make test passes -define:SKALD_HOT_RELOAD=true)")
		return
	}
	tmp, tmp_err := os.temp_directory(context.temp_allocator)
	testing.expect_value(t, tmp_err, nil)
	dir := fmt.tprintf("%s/skald-reload-%d", tmp, posix.getpid())
	testing.expect_value(t, os.make_directory_all(dir), nil)
	defer os.remove_all(dir)
	name := "reload.css"
	path := fmt.tprintf("%s/%s", dir, name)
	testing.expect_value(t, os.write_entire_file(path, "#box { width: 40px }"), nil)

	sock := fmt.tprintf("%s/ctl.sock", dir)
	ui := sk.create({size = {200, 100}, quiet = true, ignore_args = true, headless = true, control = sock})
	defer sk.destroy(ui)
	source, _ := os.read_entire_file(path, context.temp_allocator)
	sk.add_stylesheet(ui, name, string(source), {file_path = fmt.tprintf("%s/app.odin", dir)})
	sk.mount(ui, sk.col(children = {sk.col(id = "box")}))
	box := sk.find(ui, "box")
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, box).w, 40)

	testing.expect(t, !sk.reload_stylesheets(ui)) // unchanged
	testing.expect_value(t, os.write_entire_file(path, "#box { width: 120px }\n"), nil)
	testing.expect(t, sk.reload_stylesheets(ui))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, box).w, 120)

	// An error keeps the rest of the sheet, like the first load; it is reported.
	testing.expect_value(t, os.write_entire_file(path, "#box { width: 80px; colour: red }\n"), nil)
	testing.expect(t, sk.reload_stylesheets(ui))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, box).w, 80)
	testing.expect_value(t, len(sk.style_errors(ui)), 1)

	// A sheet removed by the app is no longer watched.
	sk.remove_stylesheet(ui, name)
	testing.expect_value(t, os.write_entire_file(path, "#box { width: 10px }"), nil)
	testing.expect(t, !sk.reload_stylesheets(ui))
}

// A sheet whose name is an absolute path is watched at that path (the name
// was joined to the source file's directory: a file that is not there).
@(test)
stylesheet_with_an_absolute_name_reloads_from_that_path :: proc(t: ^testing.T) {
	when !sk.SKALD_HOT_RELOAD {
		log.warn("hot reload is compiled out; this test did NOT run (make test passes -define:SKALD_HOT_RELOAD=true)")
		return
	}
	tmp, _ := os.temp_directory(context.temp_allocator)
	dir := fmt.tprintf("%s/skald-reload-abs-%d", tmp, posix.getpid())
	testing.expect_value(t, os.make_directory_all(dir), nil)
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/abs.css", dir)
	testing.expect_value(t, os.write_entire_file(path, "#box { width: 40px }"), nil)

	ui := sk.create({size = {200, 100}, quiet = true, ignore_args = true, headless = true, control = fmt.tprintf("%s/ctl.sock", dir)})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, path, "#box { width: 40px }", {file_path = fmt.tprintf("%s/elsewhere/app.odin", dir)})
	sk.mount(ui, sk.col(children = {sk.col(id = "box")}))
	box := sk.find(ui, "box")
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, box).w, 40)
	testing.expect_value(t, os.write_entire_file(path, "#box { width: 120px }\n"), nil)
	testing.expect(t, sk.reload_stylesheets(ui))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, box).w, 120)
}

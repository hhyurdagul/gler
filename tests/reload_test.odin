package skald_tests

import "core:fmt"
import "core:os"
import "core:sys/posix"
import "core:testing"
import sk "../skald"

// A stylesheet added by name next to this file is watched (debug builds,
// apps with a loop) and replaced when the file changes.
@(test)
stylesheet_reloads_when_its_file_changes :: proc(t: ^testing.T) {
	when !sk.SKALD_HOT_RELOAD do return
	name := fmt.tprintf(".reload-%d.css", posix.getpid())
	path := fmt.tprintf("%s/%s", #directory, name)
	testing.expect_value(t, os.write_entire_file(path, "#box { width: 40px }"), nil)
	defer os.remove(path)

	sock := fmt.tprintf("/tmp/skald-reload-%d.sock", posix.getpid())
	ui := sk.create({size = {200, 100}, quiet = true, ignore_args = true, headless = true, control = sock})
	defer sk.destroy(ui)
	source, _ := os.read_entire_file(path, context.temp_allocator)
	sk.add_stylesheet(ui, name, string(source))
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

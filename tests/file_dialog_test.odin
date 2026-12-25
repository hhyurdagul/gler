package gler_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "../gler"

@(private = "file")
Pick :: enum {Open, Many, Folder, Save, Link, Opened, Saved}

// Runs `commands` on an app with a button per dialog; `log` gets what each
// answer brought.
@(private = "file")
run_picks :: proc(commands: string, log: ^strings.Builder) -> (failure: string) {
	ui := gler.create({quiet = true, ignore_args = true, no_window = true, commands = commands, commands_name = "pick.txt"})
	defer gler.destroy(ui)
	inner: gler.Node
	widget := gler.widget(gler.col(id = "w", children = {gler.button("Mine", Pick.Open, id = "mine")}), new_clone(log, context.temp_allocator), proc(ui: ^gler.UI, node: gler.Node, log: ^^strings.Builder, ev: gler.Event) -> bool {
		m, ok := gler.action(ev, Pick)
		if !ok do return false
		if m == .Open do gler.pick_files(ui, Pick.Opened, owner = node)
		if m == .Opened do fmt.sbprintf(log^, "widget:%d ", len(ev.files))
		return true
	})
	widget.ref = &inner
	gler.mount(ui, gler.col(children = {
		gler.button("Open", Pick.Open, id = "open"),
		gler.button("Many", Pick.Many, id = "many"),
		gler.button("Folder", Pick.Folder, id = "folder"),
		gler.button("Save", Pick.Save, id = "save"),
		gler.button("Link", Pick.Link, id = "link"),
		gler.text("", id = "status"),
		widget,
	}))
	for gler.wait(ui) do for ev in gler.poll(ui) {
		msg := gler.action(ev, Pick) or_continue
		switch msg {
		case .Open:   gler.pick_files(ui, Pick.Opened, {{"Text", "txt;md"}})
		case .Many:   gler.pick_files(ui, Pick.Opened, many = true, data = 2)
		case .Folder: gler.pick_folder(ui, Pick.Opened)
		case .Save:   gler.pick_save_file(ui, Pick.Saved, "copy.txt")
		case .Link:   gler.open_url(ui, "https://example.org/")
		case .Opened:
			fmt.sbprintf(log, "opened[%d]", ev.action.data)
			for f in ev.files {
				data, err := gler.read_file(f, context.temp_allocator)
				fmt.sbprintf(log, ":%s=%s", f.name[strings.last_index_byte(f.name, '/') + 1:], string(data) if err == "" else "unreadable")
			}
			strings.write_byte(log, ' ')
			gler.set_text(ui, gler.find(ui, "status"), fmt.tprintf("%d picked", len(ev.files)))
		case .Saved:
			for f in ev.files do fmt.sbprintf(log, "saved:%s ", gler.write_file(f, transmute([]byte)string("written")))
		}
	}
	return strings.clone(gler.run_failure(ui), context.temp_allocator)
}

// The `files` command answers the dialogs an app opens: what was picked
// reaches the app, or the widget that asked, as its own enum.
@(test)
file_dialogs_are_answered_by_command :: proc(t: ^testing.T) {
	dir := tmp_path("gler-files-%d", os.get_pid())
	testing.expect(t, os.make_directory(dir) == nil)
	defer os.remove_all(dir)
	a, b, c := fmt.tprintf("%s/a.txt", dir), fmt.tprintf("%s/b b.md", dir), fmt.tprintf("%s/c.txt", dir)
	testing.expect(t, os.write_entire_file(a, "A") == nil && os.write_entire_file(b, "B") == nil)

	log := strings.builder_make()
	defer strings.builder_destroy(&log)
	failure := run_picks(fmt.tprintf(`
click #open
files
files "%s"
expect #status "1 picked"
click #many
files "%s" "%s"
click #open
files --cancel
expect #status "0 picked"
click #folder
files "%s"
click #save
files "%s"
click #mine
files "%s"
click #link
`, a, a, b, dir, c, a), &log)
	testing.expect_value(t, failure, "")
	testing.expect_value(t, strings.to_string(log), fmt.tprintf("opened[0]:a.txt=A opened[2]:a.txt=A:b b.md=B opened[0] opened[0]:%s=unreadable saved: widget:1 ", os.base(dir)))
	written, err := os.read_entire_file(c, context.temp_allocator)
	testing.expect(t, err == nil && string(written) == "written")

	// Asking again cancels the dialog before; what cannot be an answer fails.
	strings.builder_reset(&log)
	testing.expect_value(t, run_picks("click #open\nclick #many\nfiles --cancel\n", &log), "")
	testing.expect_value(t, strings.to_string(log), "opened[0] opened[2] ")
	bad := [][2]string {
		{"files /tmp\n", "pick.txt:1: files /tmp: no file dialog is open"},
		{"click #open\nfiles /nonexistent/x\n", "pick.txt:2: files /nonexistent/x: cannot open /nonexistent/x: not a file"},
		{"click #open\nfiles a b\n", "pick.txt:2: files a b: the dialog takes one path"},
	}
	for b in bad do testing.expect_value(t, run_picks(b[0], &log), b[1])
	// One still open as the UI goes.
	testing.expect_value(t, run_picks("click #save\n", &log), "")
}

package skald_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import sk "../skald"

@(private = "file")
Pick :: enum {Open, Many, Folder, Save, Link, Opened, Saved}

// Runs `commands` on an app with a button per dialog; `log` gets what each
// answer brought.
@(private = "file")
run_picks :: proc(commands: string, log: ^strings.Builder) -> (failure: string) {
	ui := sk.create({quiet = true, ignore_args = true, no_window = true, commands = commands, commands_name = "pick.txt"})
	defer sk.destroy(ui)
	inner: sk.Node
	widget := sk.widget(sk.col(id = "w", children = {sk.button("Mine", Pick.Open, id = "mine")}), new_clone(log, context.temp_allocator), proc(ui: ^sk.UI, node: sk.Node, log: ^^strings.Builder, ev: sk.Event) -> bool {
		m, ok := sk.action(ev, Pick)
		if !ok do return false
		if m == .Open do sk.pick_files(ui, Pick.Opened, owner = node)
		if m == .Opened do fmt.sbprintf(log^, "widget:%d ", len(ev.files))
		return true
	})
	widget.ref = &inner
	sk.mount(ui, sk.col(children = {
		sk.button("Open", Pick.Open, id = "open"),
		sk.button("Many", Pick.Many, id = "many"),
		sk.button("Folder", Pick.Folder, id = "folder"),
		sk.button("Save", Pick.Save, id = "save"),
		sk.button("Link", Pick.Link, id = "link"),
		sk.text("", id = "status"),
		widget,
	}))
	for sk.wait(ui) do for ev in sk.poll(ui) {
		msg := sk.action(ev, Pick) or_continue
		switch msg {
		case .Open:   sk.pick_files(ui, Pick.Opened, {{"Text", "txt;md"}})
		case .Many:   sk.pick_files(ui, Pick.Opened, many = true, data = 2)
		case .Folder: sk.pick_folder(ui, Pick.Opened)
		case .Save:   sk.pick_save(ui, Pick.Saved, "copy.txt")
		case .Link:   sk.open_url(ui, "https://example.org/")
		case .Opened:
			fmt.sbprintf(log, "opened[%d]", ev.action.data)
			for f in ev.files {
				data, err := sk.read_dropped(f, context.temp_allocator)
				fmt.sbprintf(log, ":%s=%s", f.name[strings.last_index_byte(f.name, '/') + 1:], string(data) if err == "" else "unreadable")
			}
			strings.write_byte(log, ' ')
			sk.set_text(ui, sk.find(ui, "status"), fmt.tprintf("%d picked", len(ev.files)))
		case .Saved:
			for f in ev.files do fmt.sbprintf(log, "saved:%s ", sk.write_picked(f, transmute([]byte)string("written")))
		}
	}
	return strings.clone(sk.run_failure(ui), context.temp_allocator)
}

// The `files` command answers the dialogs an app opens: what was picked
// reaches the app, or the widget that asked, as its own enum.
@(test)
file_dialogs_are_answered_by_command :: proc(t: ^testing.T) {
	dir := fmt.tprintf("/tmp/skald-files-%d", posix.getpid())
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
	testing.expect_value(t, strings.to_string(log), fmt.tprintf("opened[0]:a.txt=A opened[2]:a.txt=A:b b.md=B opened[0] opened[0]:%s=unreadable saved: widget:1 ", dir[len("/tmp/"):]))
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

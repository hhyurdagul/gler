#+build windows
package gler_tests

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import win "core:sys/windows"
import "core:testing"
import "core:thread"
import "core:time"
import SDL "vendor:sdl3"
import "../gler"

// The UI Automation backend (a11y_uia*.odin) as a screen reader sees it: this
// program starts itself again as an app with a window (GLER_TEST_APP), which
// the test then reads and drives through Windows, as a client in another
// process.

// --- The app ---------------------------------------------------------------

@(private = "file")
Msg :: enum {
	Save,
	Say,
	Remove,
	Ask,
	Close,
	Fold,
	Menu,
	Item,
	Pick,
	Next,
	Turns,
	From,
	To,
	Open,
	Quit,
}

@(private = "file")
CSS :: `
#root { padding: 8px; gap: 4px; overflow: auto }
#notes { width: 90px; height: 60px }
#rows { height: 60px; flex-shrink: 0 }
#page > * { flex-shrink: 0 }
`

@(init)
test_app_starts :: proc "contextless" () {
	context = runtime.default_context()
	mode := os.get_env("GLER_TEST_APP", context.temp_allocator)
	if mode == "" do return
	print_crashes()
	_ = os.set_env("SDL_VIDEO_DRIVER", "windows")
	switch mode {
	case "uia":        uia_app()
	case "window":     console_app(true)
	case "windowless": console_app(false)
	case "shell":      console_shell()
	case "clipboard":  clipboard_app()
	}
	os.exit(0)
}

@(private = "file")
uia_app :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)

	ui, err := gler.try_create({title = "UIA app", size = {560, 720}, gpu = .Off, titlebar = .System, ignore_args = true, no_control = true, no_system_fonts = true})
	if ui == nil {
		fmt.println("error", err)
		return
	}
	gler.add_stylesheet(ui, "app.css", CSS)
	_, _ = gler.add_canvas(ui, "meter", 20, 10)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.heading("Settings", 2, id = "title"),
		gler.text("Nothing yet", id = "status", role = .Status),
		gler.row(id = "bar", role = .Toolbar, label = "Tools", children = {
			gler.button("Save", Msg.Save, id = "save", tooltip = "Saves it"),
			gler.button("Say", Msg.Say, id = "say"),
			gler.button("Remove", Msg.Remove, id = "remove"),
			gler.button("Ask", Msg.Ask, id = "ask"),
			gler.button("Menu", Msg.Menu, id = "more"),
			gler.button("Next", Msg.Next, id = "next"),
			gler.button("Turns", Msg.Turns, id = "turns"),
			gler.button("Quit", Msg.Quit, id = "quit"),
			gler.button("Off", Msg.Save, id = "off", disabled = true),
		}),
		gler.col(id = "page", role = .Main, label = "Page", children = {
			gler.checkbox("Agree", true, id = "agree"),
			gler.toggle("Sound", false, id = "sound"),
			gler.row(children = {gler.text("Search for", id = "query-label"), gler.input("hello wide world", id = "query", labelled_by = "query-label")}),
			gler.input(placeholder = "Mail", id = "mail", required = true, invalid = true),
			gler.input("secret", id = "password", label = "Password", password = true),
			gler.textarea("one two\nthree", id = "notes", label = "Notes"),
			gler.slider(5, 0, 10, 1, id = "volume", label = "Volume"),
			gler.dropdown({"Red", "Blue", "Green"}, 1, id = "color", label = "Color"),
			gler.radio_group({"Small", "Large"}, 0, id = "size", label = "Size"),
			gler.tabs({"First", "Second"}, {gler.text("In the first", id = "in-first"), gler.text("In the second", id = "in-second")}, id = "tabs", label = "Views"),
			gler.row(id = "bar-of-progress", role = .Progress_Bar, label = "Done"),
			gler.clickable(gler.row(id = "fold", children = {gler.text("More")}), Msg.Fold),
			gler.para(id = "about", children = {gler.span("Read "), gler.link("the terms", Msg.Open, id = "terms")}),
			gler.canvas("meter", id = "meter", label = "Meter"),
			gler.separator(id = "line"),
			gler.row(id = "split", role = .Splitter, label = "Divider"),
			gler.list(1000, 20, id = "rows", label = "Rows"),
			gler.col(id = "tree", role = .Tree, label = "Files", children = {
				gler.clickable(gler.row(id = "leaf", role = .Tree_Item, children = {gler.text("src")}), Msg.Pick),
			}),
			gler.col(id = "table", role = .Table, label = "Sizes", children = {
				gler.row(id = "table-row", role = .Table_Row, children = {gler.col(id = "cell", role = .Cell, children = {gler.text("12 KB")})}),
			}),
			gler.input("", id = "palette", label = "Command"),
			gler.col(id = "commands", role = .List, label = "Commands", children = {
				gler.row(id = "command-1", role = .List_Item, children = {gler.text("Copy")}),
				gler.row(id = "command-2", role = .List_Item, children = {gler.text("Paste")}),
			}),
			gler.text("Going", id = "doomed"),
		}),
	}))
	gler.mount(ui, gler.dialog(id = "sure", label = "Sure?", children = {gler.button("Yes", Msg.Close, id = "yes")}))
	gler.mount(ui, gler.menu(id = "menu", label = "Actions", items = {
		gler.menu_item("Cut", Msg.Item, id = "cut"),
		gler.submenu("Sizes", {gler.menu_item("Tiny", Msg.Item, id = "tiny")}, id = "sizes"),
	}))
	gler.set_expanded(ui, gler.find(ui, "fold"), false)
	gler.set_range_value(ui, gler.find(ui, "bar-of-progress"), 40)
	gler.set_range_value(ui, gler.find(ui, "split"), 30)
	gler.set_expanded(ui, gler.find(ui, "leaf"), false)
	gler.set_role(ui, gler.find(ui, "leaf"), .Tree_Item, 1)
	gler.set_active_row(ui, gler.find(ui, "palette"), gler.find(ui, "command-1"))

	hwnd := SDL.GetPointerProperty(SDL.GetWindowProperties(ui.window.os.handle), SDL.PROP_WINDOW_WIN32_HWND_POINTER, nil)
	saved, turns, turn := 0, 0, 0
	frame: u64
	told, unfolded := false, false
	for gler.wait(ui) {
		turns += 1
		for ev in gler.poll(ui) {
			#partial switch ev.kind {
			case .Fill:
				if gler.is_valid(ui, ev.node) do gler.add(ui, ev.node, gler.text(fmt.tprintf("Row %d", ev.index + 1)))
			case .Change:
				fmt.println("change", ui.nodes[ev.node.index].id)
			case .Close:
				fmt.println("closed", ui.nodes[ev.node.index].id)
			case .Action:
				msg := gler.action(ev, Msg) or_continue
				switch msg {
				case .Save:
					saved += 1
					gler.set_text(ui, gler.find(ui, "status"), fmt.tprintf("Saved %d", saved))
				case .Say:    gler.announce(ui, "Something happened", .Assertive)
				case .Remove: gler.remove(ui, gler.find(ui, "doomed"))
				case .Ask:    gler.open_dialog(ui, gler.find(ui, "sure"))
				case .Close:  gler.close_dialog(ui, gler.find(ui, "sure"))
				case .Fold:
					unfolded = !unfolded
					gler.set_expanded(ui, ev.node, unfolded)
				case .Menu:   gler.open_popover(ui, gler.find(ui, "menu"), gler.find(ui, "more"))
				case .Item:   fmt.println("item", ui.nodes[ev.node.index].id)
				case .Pick:   gler.set_row_selected(ui, ev.node, true)
				case .Open:   fmt.println("open")
				case .Turns:  gler.after(ui, 500, Msg.From) // the press's own animations are over
				case .From:
					frame, turn = ui.frame, turns
					gler.after(ui, 1000, Msg.To)
				case .To:     fmt.println("frames in a second:", ui.frame - frame, "turns:", turns - turn)
				case .Next:   gler.set_active_row(ui, gler.find(ui, "palette"), gler.find(ui, "command-2"))
				case .Quit:   gler.quit(ui)
				}
			}
		}
		if !told { // the first batch: the list's rows, once the window shows
			told = true
			_ = SDL.RaiseWindow(ui.window.os.handle)
			// Nothing was built for a client that never asked.
			fmt.println("unasked tree:", len(ui.a11y_backend.tree))
			fmt.println("window", uintptr(hwnd))
		}
		free_all(context.temp_allocator)
	}
	// The objects clients hold share this, which outlives the UI.
	link := ui.a11y_backend.link
	if link != nil do sync.atomic_add(&link.refs, 1)
	gler.destroy(ui)
	for _, entry in track.allocation_map do fmt.println("leak", entry.size, entry.location)
	for bad in track.bad_free_array do fmt.println("bad free", bad.location)
	fmt.println("destroyed")
	// The process goes on, handling messages, until the test closes its
	// input: elements that are gone say so.
	done: bool
	input := thread.create_and_start_with_poly_data(&done, proc(done: ^bool) {
		one: [1]u8
		_, _ = os.read(os.stdin, one[:])
		sync.atomic_store(done, true)
	})
	_ = input
	for !sync.atomic_load(&done) {
		msg: win.MSG
		for win.PeekMessageW(&msg, nil, 0, 0, win.PM_REMOVE) do win.DispatchMessageW(&msg)
		time.sleep(5 * time.Millisecond)
	}
	if link == nil do return
	// COM brings the client's last releases as messages.
	for _ in 0 ..< 1000 {
		if sync.atomic_load(&link.refs) == 1 do break
		msg: win.MSG
		for win.PeekMessageW(&msg, nil, 0, 0, win.PM_REMOVE) do win.DispatchMessageW(&msg)
		time.sleep(5 * time.Millisecond)
	}
	fmt.println("references left:", sync.atomic_load(&link.refs) - 1)
}

// --- The client ------------------------------------------------------------

@(private = "file")
App :: struct {
	process: os.Process,
	input:   ^os.File, // closing it ends the app
	output:  ^os.File,
	said:    [dynamic]u8, // every line it printed
	client:  rawptr,
	root:    rawptr,
	ear:     Uc_Ear,
}

// Reads the app's output until a line starting with `word` comes: the rest of
// that line; "" and false when the app ended without it.
@(private = "file")
app_says :: proc(app: ^App, word: string) -> (string, bool) {
	from := 0
	for {
		text := string(app.said[from:])
		if at := strings.index_byte(text, '\n'); at >= 0 {
			line := strings.trim_space(text[:at])
			from += at + 1
			if strings.has_prefix(line, word) do return strings.trim_space(line[len(word):]), true
			continue
		}
		buf: [512]u8
		n, err := os.read(app.output, buf[:])
		if n <= 0 || err != nil do return "", false
		append(&app.said, ..buf[:n])
	}
}

// Drops what the app printed so far (up to what was read).
@(private = "file")
app_forget :: proc(app: ^App) {clear(&app.said)}

@(private = "file")
Expected :: struct {
	id:       string,
	control:  i32, // less 50000
	name:     string,
	patterns: string,
}

@(private = "file")
EXPECTED := []Expected {
	{"title", 20, "Settings", "ScrollItem Text"},
	{"status", 17, "Nothing yet", "ScrollItem Text"},
	{"bar", 21, "Tools", "ScrollItem"},
	{"save", 0, "Save", "Invoke ScrollItem"},
	{"page", 26, "Page", "ScrollItem"},
	{"agree", 2, "Agree", "Toggle ScrollItem"},
	{"sound", 0, "Sound", "Toggle ScrollItem"},
	{"query", 4, "Search for", "Value Text ScrollItem"},
	{"mail", 4, "Mail", "Value Text ScrollItem"},
	{"password", 4, "Password", "Value Text ScrollItem"},
	{"notes", 4, "Notes", "Value Text ScrollItem"},
	{"volume", 15, "Volume", "Value RangeValue ScrollItem"},
	{"color", 3, "Color", "Value ExpandCollapse ScrollItem"},
	{"size", 26, "Size", "Selection ScrollItem"},
	{"bar-of-progress", 12, "Done", "RangeValue ScrollItem"},
	{"fold", 0, "More", "Invoke ExpandCollapse ScrollItem"},
	{"terms", 5, "the terms", "Invoke ScrollItem"},
	{"meter", 6, "Meter", "ScrollItem"},
	{"line", 38, "", "ScrollItem"},
	{"split", 38, "Divider", "RangeValue ScrollItem"},
	{"rows", 8, "Rows", "ScrollItem"},
	{"tree", 23, "Files", "Selection ScrollItem"},
	{"leaf", 24, "src", "Invoke ExpandCollapse SelectionItem ScrollItem"},
	{"table", 36, "Sizes", "Selection ScrollItem"},
	{"table-row", 29, "12 KB", "SelectionItem ScrollItem"},
	{"cell", 29, "12 KB", "ScrollItem"},
	{"command-1", 7, "Copy", "ScrollItem"},
}

@(private = "file")
same_words :: proc(a, b: string) -> bool {
	x, y := strings.fields(a, context.temp_allocator), strings.fields(b, context.temp_allocator)
	if len(x) != len(y) do return false
	for w in x {
		found := false
		for v in y do found ||= v == w
		if !found do return false
	}
	return true
}

@(test)
uia_client_reads_and_drives_a_window :: proc(t: ^testing.T) {
	sync.guard(&screen_lock)
	app: App
	defer {
		uc_forget(&app.ear)
		delete(app.ear.heard)
		delete(app.said)
	}
	if !app_start(t, &app) do return
	defer app_end(t, &app)
	reads_tree(t, &app)
	hears_and_acts(t, &app)
	reads_text(t, &app)
	outlives(t, &app)
}

// Starts the app: this program, as itself.
@(private = "file")
app_start :: proc(t: ^testing.T, app: ^App) -> bool {
	exe, _ := os.get_executable_path(context.temp_allocator)
	env := make([dynamic]string, context.temp_allocator)
	ours, _ := os.environ(context.temp_allocator)
	for v in ours do if !strings.has_prefix(v, "SDL_VIDEO_DRIVER=") && !strings.has_prefix(v, "GLER_TEST_APP=") do append(&env, v)
	append(&env, "GLER_TEST_APP=uia")
	theirs, their_output: ^os.File
	theirs, app.input, _ = os.pipe()
	app.output, their_output, _ = os.pipe()
	err: os.Error
	app.process, err = os.process_start({command = {exe}, env = env[:], stdin = theirs, stdout = their_output, stderr = their_output})
	os.close(theirs)
	os.close(their_output)
	if !testing.expectf(t, err == nil, "cannot start %s again: %v", exe, err) do return false

	unasked, _ := app_says(app, "unasked tree:")
	testing.expect_value(t, unasked, "0") // nobody asked: nothing built
	number, there := app_says(app, "window")
	if !testing.expectf(t, there, "no window: %s", string(app.said[:])) do return false
	hwnd, _ := strconv.parse_u64(number)

	win.CoInitializeEx(nil, .MULTITHREADED)
	class, iid := CLSID_CUIAUTOMATION_8, IID_IUIAUTOMATION
	r := win.CoCreateInstance(&class, nil, 1, &iid, &app.client)
	if !testing.expectf(t, r >= 0, "no UI Automation: %x", u32(r)) do return false
	r = uc(app.client, 3, proc "system" (this: rawptr, hwnd: win.HWND, out: ^rawptr) -> win.HRESULT)(app.client, win.HWND(uintptr(hwnd)), &app.root)
	return testing.expectf(t, r >= 0 && app.root != nil, "no element for the window: %x", u32(r))
}

@(private = "file")
app_end :: proc(t: ^testing.T, app: ^App) {
	uc_release(app.root)
	uc_release(app.client)
	win.CoUninitialize()
	os.write_string(app.input, "\n") // the end of its wait
	left, _ := app_says(app, "references left:")
	testing.expect_value(t, left, "0") // every object is freed once the client let go
	if state, err := os.process_wait(app.process, 20 * time.Second); err != nil || state.exit_code != 0 {
		_ = os.process_kill(app.process)
		_, _ = app_says(app, "(the end)")
		testing.expectf(t, false, "the app ended with %v %v:\n%s", state.exit_code, err, string(app.said[:]))
	}
	os.close(app.input)
	os.close(app.output)
}

@(private = "file")
at :: proc(t: ^testing.T, app: ^App, id: string, loc := #caller_location) -> rawptr {
	el := uc_find(app.client, app.root, id)
	testing.expectf(t, el != nil, "no element #%s", id, loc = loc)
	return el
}

// The tree: every widget by its id, with its control type, name and patterns,
// and what else a screen reader says of it.
@(private = "file")
reads_tree :: proc(t: ^testing.T, app: ^App) {
	testing.expect_value(t, uc_name(app.root), "UIA app")
	testing.expect_value(t, uc_control(app.root), 50032)
	for e in EXPECTED {
		el := at(t, app, e.id)
		if el == nil do continue
		defer uc_release(el)
		testing.expectf(t, uc_control(el) == 50000 + e.control, "#%s: control type %d", e.id, uc_control(el))
		testing.expectf(t, uc_name(el) == e.name, "#%s: named %q", e.id, uc_name(el))
		testing.expectf(t, same_words(uc_patterns(el), e.patterns), "#%s: patterns %s", e.id, uc_patterns(el))
	}
	Property :: struct {
		id:       string,
		property: i32,
		value:    i32,
	}
	for p in ([]Property{
		{"title", 30173, 80052},  // heading level 2
		{"status", 30135, 1},     // polite
		{"page", 30157, 80002},   // the main landmark
		{"save", 30010, -1},      // enabled
		{"off", 30010, 0},
		{"save", 30009, -1},      // focusable
		{"title", 30009, 0},
		{"mail", 30025, -1},      // required
		{"mail", 30103, 0},       // not valid
		{"query", 30103, -1},
		{"password", 30019, -1},  // a password
		{"query", 30019, 0},
		{"save", 30022, 0},       // on screen
		{"leaf", 30154, 1},       // a tree item's level
		{"color", 30070, 0},      // collapsed
		{"command-2", 30152, 2},  // the second of two
		{"command-2", 30153, 2},
	}) {
		el := at(t, app, p.id)
		if el == nil do continue
		defer uc_release(el)
		got := uc_property_i32(el, p.property)
		testing.expectf(t, got == p.value, "#%s: property %d is %d, not %d", p.id, p.property, got, p.value)
	}
	if save := at(t, app, "save"); save != nil {
		defer uc_release(save)
		testing.expect_value(t, uc_property_str(save, 30013), "Saves it")
		testing.expect_value(t, uc_property_str(save, 30024), "Gler")
		// On the screen, in the window, and found there again.
		r := uc_bounds(save)
		testing.expectf(t, r.right > r.left && r.bottom > r.top, "bounds %v", r)
		found: rawptr
		uc(app.client, 4, proc "system" (this: rawptr, p: win.POINT, out: ^rawptr) -> win.HRESULT)(app.client, {(r.left + r.right) / 2, (r.top + r.bottom) / 2}, &found)
		if testing.expect(t, found != nil, "nothing at the button") {
			testing.expect_value(t, uc_id(found), "save")
			uc_release(found)
		}
	}
	if query := at(t, app, "query"); query != nil {
		defer uc_release(query)
		label := uc_get(query, 41)
		if testing.expect(t, label != nil, "the field's label") {
			testing.expect_value(t, uc_id(label), "query-label")
			uc_release(label)
		}
	}
	if password := at(t, app, "password"); password != nil {
		defer uc_release(password)
		testing.expect(t, !strings.contains(uc_value(password), "secret"), "a password is not told")
	}
	if color := at(t, app, "color"); color != nil {
		defer uc_release(color)
		testing.expect_value(t, uc_value(color), "Blue")
	}
	// A walk as a screen reader steps: boxes that say nothing are passed
	// through, the rows of a list count all of its rows.
	walker := uc_get(app.client, 11) // the control view
	defer uc_release(walker)
	step :: proc(walker, el: rawptr, index: int) -> rawptr {
		out: rawptr
		uc(walker, index, proc "system" (this, el: rawptr, out: ^rawptr) -> win.HRESULT)(walker, el, &out)
		return out
	}
	if rows := at(t, app, "rows"); rows != nil {
		defer uc_release(rows)
		row := step(walker, rows, 1)
		if testing.expect(t, row != nil, "a list's first row") {
			testing.expect_value(t, uc_name(row), "Row 1")
			testing.expect_value(t, uc_property_i32(row, 30153), 1000)
			second := step(walker, row, 3)
			testing.expect(t, second != nil && uc_name(second) == "Row 2", "then its second")
			back := step(walker, second, 4) if second != nil else nil
			testing.expect(t, back != nil && uc_name(back) == "Row 1", "and back")
			up := step(walker, row, 0)
			testing.expect(t, up != nil && uc_id(up) == "rows", "and up")
			for el in ([]rawptr{row, second, back, up}) do uc_release(el)
		}
	}
	if title := at(t, app, "title"); title != nil {
		defer uc_release(title)
		window := step(walker, title, 0)
		testing.expectf(t, window != nil && uc_control(window) == 50032, "the plain box around the page is passed: %q", uc_name(window) if window != nil else "")
		uc_release(window)
	}
}

// What a user of a screen reader does, and what it hears of it.
@(private = "file")
hears_and_acts :: proc(t: ^testing.T, app: ^App) {
	handlers: Uc_Handlers
	if err := uc_listen(app.client, app.root, &handlers, &app.ear); err != "" do testing.expectf(t, false, "listening: %s", err)
	defer uc_act(app.client, 38) // no handlers from here on
	hears :: proc(t: ^testing.T, app: ^App, id: i32, who: string, text := "", loc := #caller_location) {
		testing.expectf(t, uc_wait_for(&app.ear, id, who, text), "not heard: %d of #%s %q; heard: %s", id, who, text, uc_heard(&app.ear), loc = loc)
		uc_forget(&app.ear)
	}
	says :: proc(t: ^testing.T, app: ^App, line: string, loc := #caller_location) {
		_, there := app_says(app, line)
		testing.expectf(t, there, "the app did not say %q", line, loc = loc)
		app_forget(app)
	}

	save := at(t, app, "save")
	defer uc_release(save)
	testing.expect_value(t, uc_do(save, .Invoke, 0), 0)
	status := at(t, app, "status")
	defer uc_release(status)
	hears(t, app, 20024, "status") // the live region
	testing.expect_value(t, uc_name(status), "Saved 1")
	uc_do(save, .Invoke, 0)
	hears(t, app, 30005, "status", "Saved 2")

	off := at(t, app, "off")
	testing.expect_value(t, u32(uc_do(off, .Invoke, 0)), 0x80040200) // not enabled
	uc_release(off)

	agree := at(t, app, "agree")
	testing.expect_value(t, uc_pattern_int(agree, .Toggle, 1), 1)
	testing.expect_value(t, uc_do(agree, .Toggle, 0), 0)
	testing.expect_value(t, uc_pattern_int(agree, .Toggle, 1), 0)
	hears(t, app, 30086, "agree", "0")
	says(t, app, "change agree")
	uc_release(agree)

	// A field: its text set, its caret where the change was.
	query := at(t, app, "query")
	if value := uc_pattern(query, .Value); testing.expect(t, value != nil, "a field's value") {
		text := uc_bstr("hello small world")
		testing.expect_value(t, uc(value, 0, proc "system" (this: rawptr, s: win.BSTR) -> win.HRESULT)(value, text), 0)
		win.SysFreeString(text)
		testing.expect_value(t, uc_value(query), "hello small world")
		uc_release(value)
	}
	testing.expect(t, uc_wait_for(&app.ear, 20015, "query"), "its text changed")
	testing.expect(t, uc_wait_for(&app.ear, 20014, "query"), "its caret moved")
	hears(t, app, 30045, "query", "hello small world")
	says(t, app, "change query")

	volume := at(t, app, "volume")
	if range := uc_pattern(volume, .Range_Value); testing.expect(t, range != nil, "a slider's range") {
		testing.expect_value(t, [3]f64{uc_f64(range, 1), uc_f64(range, 4), uc_f64(range, 3)}, [3]f64{5, 0, 10})
		testing.expect_value(t, uc_int(range, 2), 0) // not read-only
		set :: proc(range: rawptr, v: f64) -> win.HRESULT {return uc(range, 0, proc "system" (this: rawptr, v: f64) -> win.HRESULT)(range, v)}
		testing.expect_value(t, set(range, 8), 0)
		testing.expect_value(t, uc_f64(range, 1), 8)
		testing.expect(t, set(range, 11) < 0, "past its end")
		uc_release(range)
	}
	hears(t, app, 30047, "volume", "8")
	says(t, app, "change volume")
	uc_release(volume)

	// A dropdown: opened, an option chosen.
	color := at(t, app, "color")
	testing.expect_value(t, uc_do(color, .Expand_Collapse, 0), 0)
	testing.expect_value(t, uc_pattern_int(color, .Expand_Collapse, 2), 1)
	hears(t, app, 30070, "color", "1")
	walker := uc_get(app.client, 13) // the raw view
	child :: proc(walker, el: rawptr, index: int) -> rawptr {
		out: rawptr
		if el != nil do uc(walker, index, proc "system" (this, el: rawptr, out: ^rawptr) -> win.HRESULT)(walker, el, &out)
		return out
	}
	options := child(walker, color, 1)
	green := child(walker, options, 2)
	if testing.expect(t, green != nil, "the open dropdown's options") {
		testing.expect_value(t, uc_name(green), "Green")
		testing.expect_value(t, uc_property_i32(green, 30152), 3)
		testing.expect_value(t, uc_do(green, .Selection_Item, 0), 0)
		testing.expect_value(t, uc_value(color), "Green")
	}
	says(t, app, "change color")
	for el in ([]rawptr{green, options, color}) do uc_release(el)

	// Tabs and radio buttons.
	size := at(t, app, "size")
	small := child(walker, size, 1)
	large := child(walker, small, 3)
	if testing.expect(t, large != nil, "radio buttons") {
		testing.expect_value(t, uc_pattern_int(large, .Selection_Item, 3), 0)
		uc_do(large, .Selection_Item, 0)
		testing.expect_value(t, uc_pattern_int(large, .Selection_Item, 3), 1)
		if chosen := uc_pattern(size, .Selection); testing.expect(t, chosen != nil, "what is chosen") {
			list := uc_get(chosen, 0)
			testing.expect_value(t, uc_int(list, 0), 1)
			uc_release(list)
			uc_release(chosen)
		}
	}
	for el in ([]rawptr{small, large, size}) do uc_release(el)
	uc_release(walker)

	// A disclosure, a menu with a submenu, a dialog.
	fold := at(t, app, "fold")
	testing.expect_value(t, uc_do(fold, .Expand_Collapse, 0), 0)
	hears(t, app, 30070, "fold", "1")
	uc_release(fold)
	more := at(t, app, "more")
	uc_do(more, .Invoke, 0)
	testing.expect(t, uc_wait_for(&app.ear, 20002, ""), "the window has another child")
	hears(t, app, 20003, "menu")
	sizes := at(t, app, "sizes")
	testing.expect_value(t, uc_do(sizes, .Expand_Collapse, 0), 0)
	tiny := at(t, app, "tiny")
	testing.expect_value(t, uc_do(tiny, .Invoke, 0), 0)
	says(t, app, "item tiny")
	for el in ([]rawptr{more, sizes, tiny}) do uc_release(el)
	uc_forget(&app.ear)

	ask := at(t, app, "ask")
	uc_do(ask, .Invoke, 0)
	hears(t, app, 20016, "sure")
	sure := at(t, app, "sure")
	testing.expect_value(t, uc_control(sure), 50032)
	testing.expect_value(t, uc_pattern_int(sure, .Window, 5), 1) // modal
	testing.expect_value(t, u32(uc_do(save, .Invoke, 0)), 0x80040200) // behind it
	testing.expect_value(t, uc_do(sure, .Window, 0), 0)
	says(t, app, "closed sure")
	uc_release(sure)
	uc_release(ask)

	// The focus: where the client puts it, and the row the user is on while
	// it stays in the field.
	uc_forget(&app.ear)
	testing.expect_value(t, uc_act(query, 0), 0)
	hears(t, app, 20005, "query")
	focused := uc_get(app.client, 5)
	testing.expectf(t, focused != nil && uc_id(focused) == "query", "the focus is on %q", uc_id(focused) if focused != nil else "nothing")
	uc_release(focused)
	palette := at(t, app, "palette")
	uc_act(palette, 0)
	hears(t, app, 20005, "command-1")
	next := at(t, app, "next")
	uc_do(next, .Invoke, 0)
	uc_act(palette, 0)
	hears(t, app, 20005, "command-2")
	for el in ([]rawptr{palette, next, query}) do uc_release(el)

	// An announcement.
	say := at(t, app, "say")
	uc_do(say, .Invoke, 0)
	hears(t, app, 20035, "", "Something happened (0)")
	uc_release(say)

	// An app nobody touches does nothing, though a client listens. (A few frames
	// are the desktop's: it asks for a repaint when something passed over the window.)
	turn := at(t, app, "turns")
	uc_act(turn, 0)
	uc_do(turn, .Invoke, 0)
	idle, _ := app_says(app, "frames in a second:")
	frames, _ := strconv.parse_int(idle[:max(strings.index_byte(idle, ' '), 0)])
	testing.expectf(t, idle != "" && frames <= 5, "idle for a second, frames: %s", idle)
	uc_release(turn)

	// The end of a page that scrolls is brought into view.
	doomed := at(t, app, "doomed")
	testing.expect_value(t, uc_do(doomed, .Scroll_Item, 0), 0)
	testing.expect_value(t, uc_property_i32(doomed, 30022), 0)
	uc_release(doomed)
}

// The text of a field, moved over as a screen reader does.
@(private = "file")
reads_text :: proc(t: ^testing.T, app: ^App) {
	CHARACTER, WORD, LINE, PARAGRAPH, DOCUMENT :: 0, 2, 3, 4, 6
	query := at(t, app, "query")
	defer uc_release(query)
	text := uc_pattern(query, .Text)
	if !testing.expect(t, text != nil, "a field's text") do return
	defer uc_release(text)
	uc_do(query, .Scroll_Item, 0)
	all := uc_get(text, 4)
	defer uc_release(all)
	testing.expect_value(t, uc_range_text(all), "hello small world")
	testing.expect_value(t, uc_range_text(all, 3), "hel")

	// Word by word, from the start.
	uc_range_move_end(all, 1, DOCUMENT, -1)
	word := uc_get(all, 0) // a copy
	uc_range_expand(word, WORD)
	testing.expect_value(t, uc_range_text(word), "hello ")
	testing.expect_value(t, uc_range_move(word, WORD, 1), 1)
	testing.expect_value(t, uc_range_text(word), "small ")
	rects := uc_range_rects(word)
	box := uc_bounds(query)
	testing.expectf(t, len(rects) == 4 && rects[0] > f64(box.left) && rects[0] + rects[2] < f64(box.right) && rects[2] > 10 && rects[3] > 5, "where \"small\" is: %v in %v", rects, box)
	testing.expect_value(t, uc_range_move(word, WORD, 5), 1)
	testing.expect_value(t, uc_range_text(word), "world")

	// Selected, the selection is the field's; a caret after it reads the
	// character it is before.
	testing.expect_value(t, uc_act(word, 13), 0)
	chosen := uc_first_range(uc_get(text, 2))
	if testing.expect(t, chosen != nil, "a selection") {
		testing.expect_value(t, uc_range_text(chosen), "world")
		uc_range_move_end(chosen, 1, CHARACTER, -4)
		testing.expect_value(t, uc_range_text(chosen), "w")
		uc_range_move_end(chosen, 1, CHARACTER, -1)
		testing.expect_value(t, uc_act(chosen, 13), 0)
		uc_release(chosen)
	}
	if two := uc_pattern(query, .Text_2); testing.expect(t, two != nil, "the caret's pattern") {
		active: i32
		caret: rawptr
		uc(two, 7, proc "system" (this: rawptr, active: ^i32, out: ^rawptr) -> win.HRESULT)(two, &active, &caret)
		if testing.expect(t, caret != nil, "a caret") {
			testing.expect_value(t, uc_range_text(caret), "")
			uc_range_expand(caret, CHARACTER)
			testing.expect_value(t, uc_range_text(caret), "w")
			testing.expect_value(t, uc_range_move(caret, CHARACTER, 1), 1)
			testing.expect_value(t, uc_range_text(caret), "o")
			uc_release(caret)
		}
		uc_release(two)
	}
	found: rawptr
	sought := uc_bstr("SMALL")
	uc_range_move_end(all, 1, DOCUMENT, 1)
	uc(all, 5, proc "system" (this: rawptr, s: win.BSTR, backward, ignore_case: win.BOOL, out: ^rawptr) -> win.HRESULT)(all, sought, false, true, &found)
	win.SysFreeString(sought)
	testing.expect(t, found != nil && uc_range_text(found) == "small", "found")
	order: i32
	uc(found, 2, proc "system" (this: rawptr, end: i32, other: rawptr, other_end: i32, out: ^i32) -> win.HRESULT)(found, 0, word, 0, &order)
	testing.expectf(t, order < 0, "\"small\" comes before \"world\": %d", order)
	uc_release(found)
	uc_release(word)

	// A text area's lines are those it shows.
	notes := at(t, app, "notes")
	defer uc_release(notes)
	if area := uc_pattern(notes, .Text); testing.expect(t, area != nil, "a text area's text") {
		line := uc_get(area, 4)
		uc_range_expand(line, LINE)
		first := uc_range_text(line)
		testing.expectf(t, strings.has_prefix(first, "one") && !strings.contains(first, "three"), "its first line is %q", first)
		for uc_range_move(line, LINE, 1) == 1 {}
		testing.expect_value(t, uc_range_text(line), "three")
		uc_range_expand(line, PARAGRAPH)
		uc_range_move(line, PARAGRAPH, -1)
		testing.expect_value(t, uc_range_text(line), "one two\n")
		uc_release(line)
		uc_release(area)
	}
}

// Elements held after their node is gone, then after their UI is.
@(private = "file")
outlives :: proc(t: ^testing.T, app: ^App) {
	gone :: proc(r: win.HRESULT) -> bool {return u32(r) == 0x80040201} // not available
	doomed, remove := at(t, app, "doomed"), at(t, app, "remove")
	if doomed == nil || remove == nil do return
	text := uc_pattern(doomed, .Text)
	range := uc_get(text, 4) if text != nil else nil
	testing.expect(t, range != nil && uc_range_text(range) == "Going", "its text")
	uc_do(remove, .Invoke, 0)
	control: i32
	r: win.HRESULT
	for _ in 0 ..< 100 {
		r = uc(doomed, 18, Uc_Get_Int)(doomed, &control)
		if r < 0 do break
		time.sleep(20 * time.Millisecond)
	}
	testing.expectf(t, gone(r), "an element of a removed node: %x", u32(r))
	s: win.BSTR
	r = uc(range, 9, proc "system" (this: rawptr, limit: i32, out: ^win.BSTR) -> win.HRESULT)(range, -1, &s)
	testing.expectf(t, r < 0, "a range of a removed node: %x %q", u32(r), uc_take_bstr(s))
	for p in ([]rawptr{range, text, doomed}) do uc_release(p)

	quit, save := at(t, app, "quit"), at(t, app, "save")
	invoke := uc_pattern(save, .Invoke)
	query := at(t, app, "query")
	field := uc_pattern(query, .Text)
	range = uc_get(field, 4)
	uc_do(quit, .Invoke, 0)
	_, ended := app_says(app, "destroyed")
	testing.expectf(t, ended, "the app did not end its UI: %s", string(app.said[:]))
	testing.expectf(t, !strings.contains(string(app.said[:]), "leak") && !strings.contains(string(app.said[:]), "bad free"), "%s", string(app.said[:]))
	r = uc(save, 18, Uc_Get_Int)(save, &control)
	testing.expectf(t, r < 0, "an element of a UI that is gone: %x %d", u32(r), control)
	testing.expectf(t, uc_act(invoke, 0) < 0, "a pattern of a UI that is gone")
	r = uc(range, 9, proc "system" (this: rawptr, limit: i32, out: ^win.BSTR) -> win.HRESULT)(range, -1, &s)
	testing.expectf(t, r < 0, "a range of a UI that is gone: %x", u32(r))
	for p in ([]rawptr{range, field, query, invoke, save, remove, quit}) do uc_release(p)
}

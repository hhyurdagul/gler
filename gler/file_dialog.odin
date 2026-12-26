package gler

import "base:intrinsics"
import "core:fmt"
import "core:strings"

// The system's file dialogs. Each answers with an Action event carrying the
// app's enum value, like a button: `ev.files` is what the user picked (empty:
// cancelled), `ev.text` why the dialog could not show ("" as a rule).
//
//	gler.pick_files(ui, Msg.Opened, {{"Images", "png;jpg"}}, many = true)
//	...
//	case .Opened:
//		for f in ev.files {
//			data, err := gler.read_file(f) // a dropped file's twin
//		}
//
// Without a window, and when a command (`click #open`) made the app ask, no
// dialog shows: the command `files PATH...` picks, or `files --cancel`, so
// an agent is never stuck behind a dialog it cannot reach. One dialog is
// open at a time: asking again cancels the one before.

// What a dialog offers to show: `extensions` without dots, separated by
// semicolons ("png;jpg"). All files can be shown too.
File_Filter :: struct {
	name:       string,
	extensions: string,
}

@(private)
File_Dialog_Kind :: enum u8 {
	Open,
	Folder,
	Save,
}

@(private)
FILE_DIALOG_NAMES := [File_Dialog_Kind]string {
	.Open   = "open",
	.Folder = "folder",
	.Save   = "save",
}

// The dialog the app waits for. Its strings are the UI's.
@(private)
File_Request :: struct {
	active:  bool,
	shown:   bool, // the platform's dialog answers asynchronously: `update` asks for its result (window_file_poll)
	kind:    File_Dialog_Kind,
	many:    bool,
	action:  Action,
	owner:   Node,
	name:    string,
	filters: []File_Filter,
}

// Asks the user for a file, or `many`, to open. The event is about `owner`
// (a widget gets its own so) or no node.
pick_files :: proc(ui: ^UI, msg: $T, filters: []File_Filter = nil, many := false, data := 0, owner := Node{}) where intrinsics.type_is_enum(T) {
	file_dialog(ui, {kind = .Open, many = many, action = make_action(msg, data), owner = owner, filters = filters})
}

// Asks for a folder: one file in the event, named by its path. (Not in a
// browser: `ev.text` says so.)
pick_folder :: proc(ui: ^UI, msg: $T, data := 0, owner := Node{}) where intrinsics.type_is_enum(T) {
	file_dialog(ui, {kind = .Folder, action = make_action(msg, data), owner = owner})
}

// Asks where to save, proposing `name`: one file in the event, to give to
// `write_file` with what goes in it.
pick_save_file :: proc(ui: ^UI, msg: $T, name := "", filters: []File_Filter = nil, data := 0, owner := Node{}) where intrinsics.type_is_enum(T) {
	file_dialog(ui, {kind = .Save, action = make_action(msg, data), owner = owner, name = name, filters = filters})
}

// Writes `data` to the file `pick_save_file` gave: at its path, or in a browser
// as a download of that name. Returns why it could not, "" when it did.
@(require_results)
write_file :: proc(f: User_File, data: []byte) -> string {
	when HAS_FILES {
		return sys_write_file(f.name, data)
	} else {
		return window_download(f.name, data)
	}
}

// Opens `url` with what the user has for it: a browser, a mail client.
// False when the system could not. Without a window nothing opens (the
// reply to the command that asked lists it in its events). Every kind of link
// the system knows opens, a file or another program's too: look at how a link
// starts (`https:`, `mailto:`) when it comes from someone else's text.
open_url :: proc(ui: ^UI, url: string) -> bool {
	when GLER_TOOLING do if len(ui.pending) > 0 do log_event(ui, fmt.tprintf("open_url %s", url))
	return window_open_url(ui, url) if is_window_open(ui) else true
}

@(private)
file_dialog :: proc(ui: ^UI, want: File_Request) {
	if ui.file_request.active do file_dialog_end(ui, nil)
	r := want
	r.active = true
	r.name = clone(want.name, ui.allocator)
	r.filters = make([]File_Filter, len(want.filters), ui.allocator)
	for f, k in want.filters do r.filters[k] = {clone(f.name, ui.allocator), clone(f.extensions, ui.allocator)}
	ui.file_request = r
	when GLER_TOOLING do if len(ui.pending) > 0 {
		log_event(ui, fmt.tprintf("file dialog (%s): answer with `files PATH` or `files --cancel`", FILE_DIALOG_NAMES[r.kind]))
		return
	}
	if !is_window_open(ui) do return
	if err := window_file_dialog(ui); err != "" do file_dialog_end(ui, nil, err)
}

// The open dialog's answer: its event, and the request is over.
@(private)
file_dialog_end :: proc(ui: ^UI, files: []User_File, err := "") {
	r := &ui.file_request
	if !r.active do return
	defer file_request_free(ui) // last: `files` may name what it holds (a browser's pick_save_file)
	if r.owner != {} && !is_valid(ui, r.owner) do return
	ev := Event{kind = .Action, node = r.owner, action = r.action, source = .Files, text = clone(err, ui.allocator)}
	if len(files) > 0 {
		ev.files = make([]User_File, len(files), ui.allocator)
		for f, k in files do ev.files[k] = {name = clone(f.name, ui.allocator), data = clone_slice(f.data, ui.allocator) if f.data != nil else nil, size = f.size}
	}
	append(&ui.events, ev)
}

// Forgets the request, and what the platform still shows for it.
@(private)
file_request_free :: proc(ui: ^UI) {
	r := ui.file_request
	if !r.active do return
	if r.shown do window_file_forget(ui)
	delete(r.name, ui.allocator)
	for f in r.filters {
		delete(f.name, ui.allocator)
		delete(f.extensions, ui.allocator)
	}
	delete(r.filters, ui.allocator)
	ui.file_request = {}
}

// `files PATH...` as the dialog's user would pick them: why not, or "".
@(private)
file_dialog_answer :: proc(ui: ^UI, paths: []string) -> (files: []User_File, err: string) {
	r := &ui.file_request
	if len(paths) > 1 && !r.many do return nil, "the dialog takes one path"
	files = make([]User_File, len(paths), context.temp_allocator)
	for p, k in paths {
		name := absolute(p) if HAS_FILES else p
		files[k] = {name = name}
		if !HAS_FILES || r.kind != .Open do continue
		_, size, regular := sys_stat(name)
		if !regular do return nil, fmt.tprintf("cannot open %s: not a file", name)
		files[k].size = int(size)
	}
	return files, ""
}

// `,"request":{...}`: the dialog the app waits for, or null.
@(private)
write_file_request :: proc(b: ^strings.Builder, ui: ^UI) {
	r := &ui.file_request
	strings.write_string(b, `,"request":`)
	if !r.active {
		strings.write_string(b, "null")
		return
	}
	fmt.sbprintf(b, `{{"kind":"%s","many":%v,"name":`, FILE_DIALOG_NAMES[r.kind], r.many)
	write_json_string(b, r.name)
	strings.write_string(b, `,"filters":[`)
	for f, k in r.filters {
		if k > 0 do strings.write_byte(b, ',')
		write_json_string(b, fmt.tprintf("%s (%s)", f.name, f.extensions))
	}
	strings.write_string(b, "]}")
}

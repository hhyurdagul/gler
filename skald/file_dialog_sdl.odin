#+build !js
package skald

import "base:runtime"
import "core:c"
import "core:strings"
import "core:sync"
import SDL "vendor:sdl3"

// SDL's file dialogs (portals or zenity on Linux). SDL calls back once, on
// any thread, maybe after the app stopped waiting or destroyed the UI: a
// call belongs to the UI until it is forgotten (`ui` nil), and is freed by
// whoever is last. Everything in it is on the default allocator.
@(private)
File_Call :: struct {
	ui:      ^UI, // nil: nobody waits for it
	done:    bool,
	files:   [dynamic]string,
	err:     string,
	filters: []SDL.DialogFileFilter, // SDL reads them until it calls back
	name:    cstring,
}

@(private = "file")
file_calls: sync.Mutex // guards `ui`, `done` and the result of every call

@(private)
window_file_dialog :: proc(ui: ^UI) -> string {
	r := &ui.file_request
	context.allocator = runtime.default_allocator()
	call := new(File_Call)
	call.ui = ui
	if len(r.filters) > 0 {
		call.filters = make([]SDL.DialogFileFilter, len(r.filters) + 1)
		for f, k in r.filters do call.filters[k] = {strings.clone_to_cstring(f.name), strings.clone_to_cstring(f.extensions)}
		call.filters[len(r.filters)] = {strings.clone_to_cstring("All files"), strings.clone_to_cstring("*")}
	}
	if r.name != "" do call.name = strings.clone_to_cstring(r.name)
	r.shown = true
	ui.window.os.file_call = call
	filters, n := raw_data(call.filters), c.int(len(call.filters))
	switch r.kind {
	case .Open:   SDL.ShowOpenFileDialog(file_dialog_done, call, ui.window.os.handle, filters, n, nil, r.many)
	case .Folder: SDL.ShowOpenFolderDialog(file_dialog_done, call, ui.window.os.handle, nil, false)
	case .Save:   SDL.ShowSaveFileDialog(file_dialog_done, call, ui.window.os.handle, filters, n, call.name)
	}
	return ""
}

@(private = "file")
file_dialog_done :: proc "c" (userdata: rawptr, list: [^]cstring, filter: c.int) {
	context = runtime.default_context()
	call := (^File_Call)(userdata)
	sync.mutex_lock(&file_calls)
	if call.ui == nil {
		sync.mutex_unlock(&file_calls)
		file_call_free(call)
		return
	}
	defer sync.mutex_unlock(&file_calls)
	if list == nil {
		call.err = strings.clone_from(SDL.GetError())
		if call.err == "" do call.err = "the file dialog failed"
	} else {
		for k := 0; list[k] != nil; k += 1 do append(&call.files, strings.clone_from(list[k]))
	}
	call.done = true
	window_wake(call.ui)
}

// Takes the dialog's answer, once it has one (`update`, while it shows).
@(private)
window_file_poll :: proc(ui: ^UI) {
	call := ui.window.os.file_call
	sync.mutex_lock(&file_calls)
	done := call.done
	sync.mutex_unlock(&file_calls)
	if !done do return
	files := make([]Dropped_File, len(call.files), context.temp_allocator)
	for path, k in call.files {
		_, size, regular := sys_stat(path)
		files[k] = {name = strings.clone(path, context.temp_allocator), size = int(size) if regular else -1}
	}
	err := strings.clone(call.err, context.temp_allocator)
	record_files(ui, files)
	file_dialog_end(ui, files, err)
}

// Nobody waits for the dialog any more.
@(private)
window_file_forget :: proc(ui: ^UI) {
	call := ui.window.os.file_call
	ui.window.os.file_call = nil
	if call == nil do return
	sync.mutex_lock(&file_calls)
	done := call.done
	call.ui = nil
	sync.mutex_unlock(&file_calls)
	if done do file_call_free(call) // (SDL is through with it; else file_dialog_done frees it)
}

@(private = "file")
file_call_free :: proc(call: ^File_Call) {
	context.allocator = runtime.default_allocator()
	for f in call.files do delete(f)
	delete(call.files)
	delete(call.err)
	for f in call.filters {
		delete(f.name)
		delete(f.pattern)
	}
	delete(call.filters)
	delete(call.name)
	free(call)
}

@(private)
window_open_url :: proc(ui: ^UI, url: string) -> bool {
	return SDL.OpenURL(strings.clone_to_cstring(url, context.temp_allocator))
}

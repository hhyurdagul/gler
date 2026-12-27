#+build !js
package gler

import "core:fmt"
@(require) import "core:strconv" // sys_peak_memory_kib, on Linux only
@(require) import "core:strings"
import "core:os"
import "core:time"

// The few things Gler asks of the operating system, so the rest builds for
// the web too (sys_web.odin), where there are no files, arguments or exit.

// Files can be read and written (screenshots, recordings, stylesheets).
@(private)
HAS_FILES :: true

@(private)
Sys_File :: ^os.File

@(private)
sys_read_file :: proc(path: string, allocator := context.allocator) -> ([]byte, string) {
	when ODIN_PLATFORM_SUBTARGET == .Android do if strings.has_prefix(path, "content://") do return android_read(path, allocator)
	// (A device or a pipe, `/dev/zero`, may never end.)
	if info, serr := os.stat(path, context.temp_allocator); serr == nil && info.type != .Regular do return nil, fmt.tprintf("cannot read %s: not a regular file", path)
	data, err := os.read_entire_file(path, allocator)
	if err != nil do return nil, fmt.tprintf("cannot read %s: %v", path, err)
	return data, ""
}

@(private)
sys_write_file :: proc(path: string, data: []byte) -> string {
	when ODIN_PLATFORM_SUBTARGET == .Android do if strings.has_prefix(path, "content://") do return android_write(path, data)
	if err := os.write_entire_file(path, data); err != nil do return fmt.tprintf("cannot write %s: %v", path, err)
	return ""
}

// Creates `dir` and those of its parents that are not there. (From the last one
// up: os.make_directory_all goes down from the root, which an Android app may not
// look into.)
@(private)
sys_make_dirs :: proc(dir: string) {
	if dir == "" || dir == "." || os.is_directory(dir) do return
	if up := os.dir(dir); up != dir do sys_make_dirs(up)
	_ = os.make_directory(dir)
}

@(private)
sys_dir :: proc(path: string) -> string {
	return os.dir(path)
}

// The working directory, temp-allocated ("" when unknown).
@(private)
sys_cwd :: proc() -> string {
	cwd, err := os.get_working_directory(context.temp_allocator)
	return cwd if err == nil else ""
}

@(private)
sys_stdout :: proc(s: string) {
	os.write_string(os.stdout, s)
}

@(private)
sys_exit :: proc(code: int) -> ! {
	os.exit(code)
}

@(private)
sys_args :: proc() -> []string {
	return os.args
}

// The program's name without directory or extension ("app" when unknown).
@(private)
program_name :: proc() -> string {
	return os.stem(os.args[0]) if len(os.args) > 0 else "app"
}

// Modification time and size of the regular file `path`; ok = false when it
// is not one or cannot be read.
@(private)
sys_stat :: proc(path: string) -> (modified: time.Time, size: i64, ok: bool) {
	info, err := os.stat(path, context.temp_allocator)
	if err != nil || info.type != .Regular do return
	return info.modification_time, info.size, true
}

// When the running program was built: its file's time.
@(private)
sys_program_modified :: proc() -> (modified: time.Time, ok: bool) {
	path, err := os.get_executable_path(context.temp_allocator)
	if err != nil do return
	modified, _, ok = sys_stat(path)
	return
}

// A file written line by line (recordings), created or truncated.
@(private)
sys_create :: proc(path: string) -> (Sys_File, string) {
	f, err := os.create(path)
	if err != nil do return nil, fmt.tprintf("cannot write %s: %v", path, err)
	return f, ""
}

// Writes all of `s`; "" on success, else why it failed (temp allocated).
@(private)
sys_append :: proc(f: Sys_File, s: string) -> string {
	n, err := os.write_string(f, s)
	if err != nil do return fmt.tprintf("%v", err)
	if n < len(s) do return "short write"
	return ""
}

// Closes `f`, flushing what the system still holds; "" on success.
@(private)
sys_close :: proc(f: Sys_File) -> string {
	if err := os.close(f); err != nil do return fmt.tprintf("%v", err)
	return ""
}

// The most memory the process has had resident, in KiB; 0 where unknown.
// Linux's VmHWM counts only this program (getrusage's maximum also counts
// the memory of the process that started it, as it was before exec).
@(private)
sys_peak_memory_kib :: proc() -> int {
	when ODIN_OS == .Linux {
		data, err := os.read_entire_file("/proc/self/status", context.temp_allocator)
		if err != nil do return 0
		s := string(data)
		for line in strings.split_lines_iterator(&s) {
			if !strings.has_prefix(line, "VmHWM:") do continue
			kib, _ := strconv.parse_int(strings.trim_space(strings.trim_suffix(line[len("VmHWM:"):], "kB")))
			return kib
		}
	}
	return 0
}

// What is in directory `dir`, in the temp allocator; nothing when it cannot
// be read. (os.read_all_directory_by_path gives nothing at all when one
// file goes while it reads: another app that ends, a font uninstalled.)
@(private)
list_dir :: proc(dir: string) -> []os.File_Info {
	f, err := os.open(dir)
	if err != nil do return nil
	defer os.close(f)
	it := os.read_directory_iterator_create(f)
	defer os.read_directory_iterator_destroy(&it)
	out := make([dynamic]os.File_Info, context.temp_allocator)
	for info in os.read_directory_iterator(&it) {
		if info.name == "" do continue // it went
		if kept, clone_err := os.file_info_clone(info, context.temp_allocator); clone_err == nil do append(&out, kept)
	}
	return out[:]
}

#+build js
package gler

import "base:intrinsics"
import "core:fmt"
import "core:strings"
import "core:time"

// The browser has no files, arguments or process exit: file operations fail
// with a message, so commands that write files say why (screenshots reply
// with a data URL instead), and images and stylesheets come as bytes.

@(private)
HAS_FILES :: false

@(private)
NO_FILES :: "there is no file system in the browser"

@(private)
Sys_File :: rawptr

@(private)
sys_read_file :: proc(path: string, allocator := context.allocator) -> ([]byte, string) {
	return nil, fmt.tprintf("cannot read %s: %s", path, NO_FILES)
}

@(private)
sys_write_file :: proc(path: string, data: []byte) -> string {
	return fmt.tprintf("cannot write %s: %s", path, NO_FILES)
}

// No system fonts: fallback uses the font-family list's fonts only.
@(private)
sys_font_files :: proc(allocator := context.allocator) -> []string {
	return nil
}

@(private)
sys_open_read :: proc(path: string) -> (f: Sys_File, size: int, ok: bool) {
	return
}

@(private)
sys_read_at :: proc(f: Sys_File, offset, n: int, allocator := context.allocator) -> []byte {
	return nil
}

@(private)
sys_make_dirs :: proc(dir: string) {}

@(private)
sys_dir :: proc(path: string) -> string {
	slash := strings.last_index_byte(path, '/')
	return path[:slash] if slash >= 0 else "."
}

@(private)
sys_cwd :: proc() -> string {
	return ""
}

// Standard output is the browser's console.
@(private)
sys_stdout :: proc(s: string) {
	fmt.print(s)
}

@(private)
sys_exit :: proc(code: int) -> ! {
	panic(fmt.tprintf("gler: exit %d", code))
}

@(private)
sys_args :: proc() -> []string {
	return nil
}

// The program's name: a page has no arguments to take it from.
@(private)
program_name :: proc() -> string {
	return "app"
}

@(private)
sys_stat :: proc(path: string) -> (modified: time.Time, size: i64, ok: bool) {
	return
}

@(private)
sys_program_modified :: proc() -> (modified: time.Time, ok: bool) {
	return
}

@(private)
sys_create :: proc(path: string) -> (Sys_File, string) {
	return nil, fmt.tprintf("cannot write %s: %s", path, NO_FILES)
}

@(private)
sys_append :: proc(f: Sys_File, s: string) -> string {
	return NO_FILES
}

@(private)
sys_close :: proc(f: Sys_File) -> string {
	return ""
}

// The module's memory in KiB: it only grows, so its size is its peak.
@(private)
sys_peak_memory_kib :: proc() -> int {
	return intrinsics.wasm_memory_size(0) * 64
}

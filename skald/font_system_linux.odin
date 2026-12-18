#+build linux
package skald

import "core:fmt"
import "core:strings"
import "core:sys/linux"

// walk_font_dir (font_system.odin) on Linux: a directory's entries come with
// their types (getdents64), where core:os opens, stats and names each entry
// (four system calls a file: about 3,500 for 900 fonts). Files are named as
// core:os names them, from the directory's own path with links resolved.
@(private)
walk_font_dir_linux :: proc(dir: string, out: ^[dynamic]string, seen: ^map[string]bool, allocator := context.allocator, depth: int) {
	if depth > 8 do return
	fd, err := linux.open(strings.clone_to_cstring(dir, context.temp_allocator), {.DIRECTORY, .CLOEXEC})
	if err != .NONE do return
	defer linux.close(fd)
	st: linux.Stat
	if linux.fstat(fd, &st) != .NONE do return
	key := fmt.tprintf("%x:%x", st.dev, st.ino)
	if key in seen do return
	seen[key] = true
	link: [32]u8
	path_buf: [4096]u8
	n, link_err := linux.readlink(cstring(raw_data(fmt.bprintf(link[:len(link) - 1], "/proc/self/fd/%d", fd))), path_buf[:])
	if link_err != .NONE || n <= 0 || n == len(path_buf) || path_buf[0] != '/' do return
	base := strings.trim_right(string(path_buf[:n]), "/")
	entries := make([]u8, 8192, context.temp_allocator)
	for {
		got, read_err := linux.getdents(fd, entries)
		if read_err != .NONE || got <= 0 do return
		offset := 0
		for d in linux.dirent_iterate_buf(entries[:got], &offset) {
			name := linux.dirent_name(d)
			if name == "." || name == ".." do continue
			type := d.type
			if type == .UNKNOWN {
				// Some file systems leave the type to a stat.
				est: linux.Stat
				if linux.fstatat(fd, strings.clone_to_cstring(name, context.temp_allocator), &est, {.SYMLINK_NOFOLLOW}) != .NONE do continue
				switch {
				case linux.S_ISDIR(est.mode): type = .DIR
				case linux.S_ISREG(est.mode): type = .REG
				case linux.S_ISLNK(est.mode): type = .LNK
				}
			}
			#partial switch type {
			case .DIR:
				walk_font_dir_linux(strings.concatenate({base, "/", name}, context.temp_allocator), out, seen, allocator, depth + 1)
			case .REG, .LNK:
				if is_font_file_name(name) {
					append(out, strings.concatenate({base, "/", name}, allocator))
				} else if type == .LNK {
					walk_font_dir_linux(strings.concatenate({base, "/", name}, context.temp_allocator), out, seen, allocator, depth + 1)
				}
			}
		}
	}
}

#+build !js
package skald

import "core:os"
import "core:strings"

// System font files for fallback, walked recursively. Linux and the BSDs: the
// directories fontconfig is configured with (its <dir>s, following
// <include>s) and the usual ones. macOS: /System/Library/Fonts,
// /Library/Fonts and ~/Library/Fonts. Windows: %WINDIR%\Fonts and the
// per-user %LOCALAPPDATA%\Microsoft\Windows\Fonts.

@(private)
sys_font_files :: proc(allocator := context.allocator) -> []string {
	dirs := make([dynamic]string, context.temp_allocator)
	when ODIN_OS == .Windows {
		windir := os.get_env("WINDIR", context.temp_allocator)
		if windir == "" do windir = os.get_env("SystemRoot", context.temp_allocator)
		if windir == "" do windir = `C:\Windows`
		append(&dirs, strings.concatenate({windir, `\Fonts`}, context.temp_allocator))
		if local := os.get_env("LOCALAPPDATA", context.temp_allocator); local != "" {
			append(&dirs, strings.concatenate({local, `\Microsoft\Windows\Fonts`}, context.temp_allocator))
		}
	} else when ODIN_OS == .Darwin {
		append(&dirs, "/System/Library/Fonts", "/Library/Fonts")
		if home := os.get_env("HOME", context.temp_allocator); home != "" {
			append(&dirs, strings.concatenate({home, "/Library/Fonts"}, context.temp_allocator))
		}
	} else {
		home := os.get_env("HOME", context.temp_allocator)
		data_home := os.get_env("XDG_DATA_HOME", context.temp_allocator)
		if data_home == "" && home != "" do data_home = strings.concatenate({home, "/.local/share"}, context.temp_allocator)
		conf := os.get_env("FONTCONFIG_FILE", context.temp_allocator)
		read_fontconfig(conf if conf != "" else "/etc/fonts/fonts.conf", home, data_home, &dirs, 0)
		if data_home != "" do append(&dirs, strings.concatenate({data_home, "/fonts"}, context.temp_allocator))
		if home != "" do append(&dirs, strings.concatenate({home, "/.fonts"}, context.temp_allocator))
		append(&dirs, "/usr/share/fonts", "/usr/local/share/fonts")
	}
	out := make([dynamic]string, allocator)
	seen := make(map[string]bool, context.temp_allocator)
	for d in dirs do walk_font_dir(d, &out, &seen, allocator, 0)
	return out[:]
}

// The <dir>s of fontconfig file (or directory of .conf files) `path`.
@(private = "file")
read_fontconfig :: proc(path, home, data_home: string, dirs: ^[dynamic]string, depth: int) {
	if depth > 8 do return
	if info, err := os.stat(path, context.temp_allocator); err == nil && info.type == .Directory {
		entries, _ := os.read_all_directory_by_path(path, context.temp_allocator)
		for e in entries do if strings.has_suffix(e.name, ".conf") do read_fontconfig(e.fullpath, home, data_home, dirs, depth + 1)
		return
	}
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil do return
	text := string(data)
	base := path[:max(strings.last_index_byte(path, '/'), 0)]
	for tag in ([?]string{"dir", "include"}) {
		rest := text
		open := strings.concatenate({"<", tag}, context.temp_allocator)
		close := strings.concatenate({"</", tag, ">"}, context.temp_allocator)
		for {
			at := strings.index(rest, open)
			if at < 0 do break
			rest = rest[at + len(open):]
			if len(rest) == 0 || (rest[0] != '>' && rest[0] != ' ') do continue // <directory...>, <includes...>
			gt := strings.index_byte(rest, '>')
			end := strings.index(rest, close)
			if gt < 0 || end < gt do continue
			attrs, value := rest[:gt], strings.trim_space(rest[gt + 1:end])
			rest = rest[end:]
			switch {
			case strings.contains(attrs, `prefix="xdg"`): value = strings.concatenate({data_home, "/", value}, context.temp_allocator)
			case strings.has_prefix(value, "~"):           value = strings.concatenate({home, value[1:]}, context.temp_allocator)
			case !strings.has_prefix(value, "/"):          value = strings.concatenate({base, "/", value}, context.temp_allocator)
			}
			if tag == "dir" {
				append(dirs, value)
			} else {
				read_fontconfig(value, home, data_home, dirs, depth + 1)
			}
		}
	}
}

@(private = "file")
walk_font_dir :: proc(dir: string, out: ^[dynamic]string, seen: ^map[string]bool, allocator := context.allocator, depth: int) {
	if depth > 8 || dir in seen do return
	seen[dir] = true
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return
	for e in entries {
		#partial switch e.type {
		case .Directory:
			walk_font_dir(e.fullpath, out, seen, allocator, depth + 1)
		case .Regular, .Symlink:
			name := strings.to_lower(e.name, context.temp_allocator)
			for ext in ([?]string{".ttf", ".otf", ".ttc", ".otc"}) do if strings.has_suffix(name, ext) {
				append(out, strings.clone(e.fullpath, allocator))
				break
			}
		}
	}
}

// `n` bytes of file `path` from `offset` (fewer at its end; nil when it
// cannot be read).
@(private)
sys_read_at :: proc(path: string, offset, n: int, allocator := context.allocator) -> []byte {
	f, err := os.open(path)
	if err != nil do return nil
	defer os.close(f)
	buf := make([]byte, n, allocator)
	got, _ := os.read_at(f, buf, i64(offset))
	return buf[:got]
}

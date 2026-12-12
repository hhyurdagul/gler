#+build !js
package skald

import "core:fmt"
import "core:os"
import "core:strings"

// System font files for fallback, walked recursively. Linux and the BSDs: the
// directories fontconfig is configured with (its <dir>s, following
// <include>s) and the usual ones. macOS: /System/Library/Fonts,
// /Library/Fonts and ~/Library/Fonts. Windows: %WINDIR%\Fonts and the
// per-user %LOCALAPPDATA%\Microsoft\Windows\Fonts.

// The places a fontconfig file's relative names and `prefix="xdg"` start from.
@(private = "file")
Fontconfig_Env :: struct {
	home:        string,
	data_home:   string, // XDG_DATA_HOME: <dir prefix="xdg">
	config_home: string, // XDG_CONFIG_HOME: <include prefix="xdg">
}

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
		env := Fontconfig_Env {
			home        = os.get_env("HOME", context.temp_allocator),
			data_home   = os.get_env("XDG_DATA_HOME", context.temp_allocator),
			config_home = os.get_env("XDG_CONFIG_HOME", context.temp_allocator),
		}
		if env.data_home == "" && env.home != "" do env.data_home = strings.concatenate({env.home, "/.local/share"}, context.temp_allocator)
		if env.config_home == "" && env.home != "" do env.config_home = strings.concatenate({env.home, "/.config"}, context.temp_allocator)
		read_fontconfig(fontconfig_main(), env, &dirs, 0)
		// As fontconfig does: its configuration names the directories. The
		// usual ones only without a configuration (or one naming none).
		if len(dirs) == 0 {
			if env.data_home != "" do append(&dirs, strings.concatenate({env.data_home, "/fonts"}, context.temp_allocator))
			if env.home != "" do append(&dirs, strings.concatenate({env.home, "/.fonts"}, context.temp_allocator))
			append(&dirs, "/usr/share/fonts", "/usr/local/share/fonts")
		}
	}
	out := make([dynamic]string, allocator)
	seen := make(map[string]bool, context.temp_allocator)
	for d in dirs do walk_font_dir(d, &out, &seen, allocator, 0)
	return out[:]
}

// fontconfig's main file: FONTCONFIG_FILE (a relative name is looked up in
// the directories of FONTCONFIG_PATH, then /etc/fonts), else fonts.conf there.
@(private = "file")
fontconfig_main :: proc() -> string {
	file := os.get_env("FONTCONFIG_FILE", context.temp_allocator)
	if file == "" do file = "fonts.conf"
	if strings.has_prefix(file, "/") do return file
	path := os.get_env("FONTCONFIG_PATH", context.temp_allocator)
	for dir in strings.split(path, ":", context.temp_allocator) {
		if dir == "" do continue
		candidate := strings.concatenate({dir, "/", file}, context.temp_allocator)
		if os.exists(candidate) do return candidate
	}
	return strings.concatenate({"/etc/fonts/", file}, context.temp_allocator)
}

// `text` without its <!-- ... --> comments (an unterminated one runs to the
// end), temp-allocated.
@(private = "file")
strip_xml_comments :: proc(text: string) -> string {
	if !strings.contains(text, "<!--") do return text
	b := strings.builder_make(0, len(text), context.temp_allocator)
	rest := text
	for {
		at := strings.index(rest, "<!--")
		if at < 0 {
			strings.write_string(&b, rest)
			break
		}
		strings.write_string(&b, rest[:at])
		end := strings.index(rest[at + 4:], "-->")
		if end < 0 do break
		rest = rest[at + 4 + end + 3:]
	}
	return strings.to_string(b)
}

// The <dir>s of fontconfig file (or directory of .conf files) `path`.
@(private = "file")
read_fontconfig :: proc(path: string, env: Fontconfig_Env, dirs: ^[dynamic]string, depth: int) {
	if depth > 8 do return
	if info, err := os.stat(path, context.temp_allocator); err == nil && info.type == .Directory {
		entries, _ := os.read_all_directory_by_path(path, context.temp_allocator)
		for e in entries do if strings.has_suffix(e.name, ".conf") do read_fontconfig(e.fullpath, env, dirs, depth + 1)
		return
	}
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil do return
	text := strip_xml_comments(string(data))
	base := path[:max(strings.last_index_byte(path, '/'), 0)]
	for tag in ([?]string{"dir", "include"}) {
		rest := text
		open := strings.concatenate({"<", tag}, context.temp_allocator)
		close := strings.concatenate({"</", tag, ">"}, context.temp_allocator)
		for {
			at := strings.index(rest, open)
			if at < 0 do break
			rest = rest[at + len(open):]
			if len(rest) == 0 || (rest[0] != '>' && rest[0] != ' ' && rest[0] != '\t' && rest[0] != '\n' && rest[0] != '\r') do continue // <directory...>, <includes...>
			gt := strings.index_byte(rest, '>')
			end := strings.index(rest, close)
			if gt < 0 || end < gt do continue
			attrs, value := rest[:gt], strings.trim_space(rest[gt + 1:end])
			rest = rest[end:]
			xdg := strings.contains(attrs, `prefix="xdg"`) || strings.contains(attrs, `prefix='xdg'`)
			switch {
			case xdg:
				// <dir> counts from XDG_DATA_HOME, <include> from XDG_CONFIG_HOME.
				from := env.data_home if tag == "dir" else env.config_home
				value = strings.concatenate({from, "/", value}, context.temp_allocator)
			case strings.has_prefix(value, "~"):  value = strings.concatenate({env.home, value[1:]}, context.temp_allocator)
			case !strings.has_prefix(value, "/"): value = strings.concatenate({base, "/", value}, context.temp_allocator)
			}
			if tag == "dir" {
				append(dirs, value)
			} else {
				read_fontconfig(value, env, dirs, depth + 1)
			}
		}
	}
}

// Adds the font files under `dir` (a symlink to a directory is followed, as
// NixOS profiles are made of them; a directory is walked once, however many
// links lead to it).
@(private = "file")
walk_font_dir :: proc(dir: string, out: ^[dynamic]string, seen: ^map[string]bool, allocator := context.allocator, depth: int) {
	if depth > 8 do return
	info, stat_err := os.stat(dir, context.temp_allocator)
	if stat_err != nil || info.type != .Directory do return
	// By device and inode where the system has them, else by path.
	key := fmt.tprintf("%x:%x", info.device, info.inode) if info.inode != 0 else dir
	if key in seen do return
	seen[key] = true
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return
	for e in entries {
		#partial switch e.type {
		case .Directory:
			walk_font_dir(e.fullpath, out, seen, allocator, depth + 1)
		case .Regular, .Symlink:
			name := strings.to_lower(e.name, context.temp_allocator)
			font := false
			for ext in ([?]string{".ttf", ".otf", ".ttc", ".otc"}) do if strings.has_suffix(name, ext) {
				append(out, strings.clone(e.fullpath, allocator))
				font = true
				break
			}
			if e.type == .Symlink && !font do walk_font_dir(e.fullpath, out, seen, allocator, depth + 1)
		}
	}
}

// `n` bytes of file `path` from `offset` (fewer at its end; nil when it
// cannot be read, `offset` is negative or `n` is not positive). Never more
// than the file holds, whatever `n` a damaged font's table directory asks.
@(private)
sys_read_at :: proc(path: string, offset, n: int, allocator := context.allocator) -> []byte {
	if offset < 0 || n <= 0 do return nil
	f, err := os.open(path)
	if err != nil do return nil
	defer os.close(f)
	size, size_err := os.file_size(f)
	if size_err != nil || i64(offset) >= size do return nil
	buf := make([]byte, int(min(i64(n), size - i64(offset))), allocator)
	got, _ := os.read_at(f, buf, i64(offset))
	return buf[:got]
}

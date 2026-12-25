#+build !js
package skald

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

// This process's socket: <control dir>/<program>-<pid>.sock
@(private)
default_control_path :: proc() -> string {
	when ODIN_PLATFORM_SUBTARGET == .Android do return fmt.tprintf("skald-%s", sys_args()[0]) // (the package)
	return fmt.tprintf("%s/%s-%d.sock", control_dir(), program_name(), os.get_pid())
}

// A running instance of this program that listens on its default socket.
@(private)
Instance :: struct {
	pid:  int,
	path: string,
	busy: bool, // connecting timed out: running, but not answering now
}

// How long discovery waits for one socket to accept before calling the app
// busy, and how long startup waits for another process that is reaping,
// opening or closing the same path.
@(private)
PROBE_MS :: 1000
@(private)
LOCK_MS :: 2000

// Running instances of this program, found by their sockets. Sockets nobody
// listens on any more (the app crashed) are removed on the way. With
// `only_pid` just that instance's entry is looked at. `err` says why the
// socket directory cannot be used.
@(private)
find_instances :: proc(only_pid := 0) -> (instances: []Instance, err: string) {
	dir := control_dir()
	if os.exists(dir) {
		if err = private_dir(dir, false); err != "" do return nil, err
	}
	return scan_instances(dir, program_name(), only_pid, PROBE_MS), ""
}

// `find_instances` in `dir` for sockets named <program>-<pid>.sock. Only
// sockets of this user are looked at; anything else is left alone.
// Internal: may change in any release.
scan_instances :: proc(dir, program: string, only_pid: int, probe_ms: int) -> []Instance {
	prefix := strings.concatenate({program, "-"}, context.temp_allocator)
	entries := list_dir(dir)
	out := make([dynamic]Instance, context.temp_allocator)
	for e in entries {
		if !strings.has_prefix(e.name, prefix) || !strings.has_suffix(e.name, ".sock") do continue
		pid, ok := strconv.parse_int(e.name[len(prefix):len(e.name) - len(".sock")])
		if !ok || (only_pid != 0 && pid != only_pid) do continue
		path := fmt.tprintf("%s/%s", dir, e.name)
		id, kind := socket_file(path)
		if kind != .Socket do continue
		fd, res, _ := dial(path, probe_ms)
		switch res {
		case .Connected:
			mine := peer_is_me(fd)
			socket_close(fd)
			if mine do append(&out, Instance{pid, path, false})
		case .Timeout:
			append(&out, Instance{pid, path, true})
		case .Refused:
			reap_stale(path, id, probe_ms)
		case .Gone, .Failed:
		}
	}
	return out[:]
}

// Removes the socket at `path` if it is still the stale one `seen` (no
// listener). Under the path's lock, which the app of a socket holds as long as
// it lives.
@(private)
reap_stale :: proc(path: string, seen: File_Id, probe_ms: int) -> bool {
	lock, locked := lock_path(path, 0)
	if !locked do return false // someone is opening or closing it right now
	defer unlock_path(&lock, path)
	if now, kind := socket_file(path); kind != .Socket || now != seen do return false
	fd, res, _ := dial(path, probe_ms, mine = true)
	if res == .Connected do socket_close(fd)
	if res != .Refused do return false
	return remove_socket_file(path)
}

// Removes the file at `path` only while it is still the socket `id`.
@(private)
unlink_if_same :: proc(path: string, id: File_Id) -> bool {
	at, kind := socket_file(path)
	return kind == .Socket && at == id && remove_socket_file(path)
}

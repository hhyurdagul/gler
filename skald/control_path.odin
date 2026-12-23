#+build !js
package skald

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

// This process's socket: <control dir>/<program>-<pid>.sock
@(private)
default_control_path :: proc() -> string {
	return fmt.tprintf("%s/%s-%d.sock", control_dir(), program_name(), os.get_pid())
}

// A running instance of this program that listens on its default socket.
Instance :: struct {
	pid:  int,
	path: string,
	busy: bool, // connecting timed out: running, but not answering now
}

// How long discovery waits for one socket to accept before calling the app
// busy, and how long startup and shutdown wait for another process that is
// reaping or opening the same path.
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
scan_instances :: proc(dir, program: string, only_pid: int, probe_ms: int) -> []Instance {
	prefix := strings.concatenate({program, "-"}, context.temp_allocator)
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return nil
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
// listener). Under the path's lock, which every opener holds from before
// its bind until it listens: a socket that was just bound refuses
// connections too, and must not be taken for a dead one.
@(private)
reap_stale :: proc(path: string, seen: File_Id, probe_ms: int) -> bool {
	lock, locked := lock_path(path, 0)
	if !locked do return false // someone is opening or closing it right now
	defer unlock_path(&lock)
	if now, kind := socket_file(path); kind != .Socket || now != seen do return false
	fd, res, _ := dial(path, probe_ms)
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

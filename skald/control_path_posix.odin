#+build linux, darwin, freebsd, openbsd, netbsd
package skald

import "core:c"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"

// The directory of the default sockets, private to this user:
// $XDG_RUNTIME_DIR/skald, or without it <$TMPDIR | /tmp>/skald-<uid>. It is
// created 0700 and checked before use (`private_dir`).
@(private)
control_dir :: proc() -> string {
	if dir := os.get_env("XDG_RUNTIME_DIR", context.temp_allocator); dir != "" do return fmt.tprintf("%s/skald", strings.trim_right(dir, "/"))
	dir := strings.trim_right(os.get_env("TMPDIR", context.temp_allocator), "/")
	if dir == "" do dir = "/tmp"
	return fmt.tprintf("%s/skald-%d", dir, posix.geteuid())
}

@(private)
cstr :: proc(s: string) -> cstring {
	return strings.clone_to_cstring(s, context.temp_allocator)
}

// `dir` exists, is a real directory (not a link) of this user and closed to
// everyone else; "" when it is, else why not. With `create` a missing one is
// made 0700 first. Nothing is trusted that another account could have put
// there: the socket's own mode protects the socket, but a directory someone
// else owns could swap, hide or fake it.
private_dir :: proc(dir: string, create: bool) -> string {
	cdir := cstr(dir)
	if create && posix.mkdir(cdir, {.IRUSR, .IWUSR, .IXUSR}) == .OK {
		// Created by us: umask may have taken bits away.
		if posix.chmod(cdir, {.IRUSR, .IWUSR, .IXUSR}) != .OK do return fmt.tprintf("cannot set the mode of %s: %s", dir, posix.strerror())
	} else if create && posix.errno() != .EEXIST {
		return fmt.tprintf("cannot create %s: %s", dir, posix.strerror())
	}
	st: posix.stat_t
	if posix.lstat(cdir, &st) != .OK do return fmt.tprintf("cannot use %s: %s", dir, posix.strerror())
	if !posix.S_ISDIR(st.st_mode) do return fmt.tprintf("%s is not a directory (a link?); refusing to use it", dir)
	if st.st_uid != posix.geteuid() do return fmt.tprintf("%s belongs to another user (uid %d); refusing to use it", dir, st.st_uid)
	if st.st_mode & {.IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH} != {} do return fmt.tprintf("%s is accessible to other users; refusing to use it (chmod 700 it)", dir)
	return ""
}

// This process's socket: <control dir>/<program>-<pid>.sock
@(private)
default_control_path :: proc() -> string {
	return fmt.tprintf("%s/%s-%d.sock", control_dir(), program_name(), posix.getpid())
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
		st, is_ours := own_socket(path)
		if !is_ours do continue
		fd, res, _ := dial(path, probe_ms)
		switch res {
		case .Connected:
			mine := peer_is_me(fd)
			posix.close(fd)
			if mine do append(&out, Instance{pid, path, false})
		case .Timeout:
			append(&out, Instance{pid, path, true})
		case .Refused:
			reap_stale(path, st, probe_ms)
		case .Gone, .Failed:
		}
	}
	return out[:]
}

// `path` is a socket owned by this user (lstat, no links followed).
@(private)
own_socket :: proc(path: string) -> (st: posix.stat_t, ok: bool) {
	if posix.lstat(cstr(path), &st) != .OK do return {}, false
	return st, posix.S_ISSOCK(st.st_mode) && st.st_uid == posix.geteuid()
}

// Removes the socket at `path` if it is still the stale one `seen` (no
// listener). Under the path's lock, which every opener holds from before
// its bind until it listens: a socket that was just bound refuses
// connections too, and must not be taken for a dead one.
@(private)
reap_stale :: proc(path: string, seen: posix.stat_t, probe_ms: int) -> bool {
	lock, locked := lock_path(path, 0)
	if !locked do return false // someone is opening or closing it right now
	defer unlock_path(&lock)
	now, ours := own_socket(path)
	if !ours || now.st_dev != seen.st_dev || now.st_ino != seen.st_ino do return false
	fd, res, _ := dial(path, probe_ms)
	if res == .Connected do posix.close(fd)
	if res != .Refused do return false
	return posix.unlink(cstr(path)) == .OK
}

// What the lock file of a path protects: no two processes open, reap or
// close the same socket path at once. flock is per open file, so it also
// separates two apps of one process.
@(private)
Path_Lock :: struct {
	fd:   posix.FD,
	path: cstring,
}

foreign import libc "system:c"

@(private)
foreign libc {
	@(link_name = "flock") c_flock :: proc(fd: c.int, op: c.int) -> c.int ---
}

@(private)
LOCK_EX :: 2
@(private)
LOCK_NB :: 4

// Takes the lock of socket `path`, waiting up to `wait_ms`. The lock file
// (<path>.lock) is removed on release, so after locking it must still be the
// file at the path: else its holder released it between our open and lock.
@(private)
lock_path :: proc(path: string, wait_ms: int) -> (lock: Path_Lock, ok: bool) {
	lp := cstr(strings.concatenate({path, ".lock"}, context.temp_allocator))
	deadline := monotonic_ms() + i64(wait_ms)
	for {
		fd := posix.open(lp, {.CREAT, .RDWR, .NOFOLLOW, .CLOEXEC}, {.IRUSR, .IWUSR})
		if fd < 0 do return {}, false
		if c_flock(c.int(fd), LOCK_EX | LOCK_NB) == 0 {
			held, linked: posix.stat_t
			if posix.fstat(fd, &held) == .OK && posix.lstat(lp, &linked) == .OK && held.st_ino == linked.st_ino && held.st_dev == linked.st_dev {
				return {fd, lp}, true
			}
			posix.close(fd)
			// The holder released it between our open and lock: try again,
			// within the deadline (a wait of 0 tries once more, not forever).
			if monotonic_ms() >= deadline do return {}, false
			continue
		}
		posix.close(fd)
		if monotonic_ms() >= deadline do return {}, false
		sleep_ms(2)
	}
}

@(private)
unlock_path :: proc(lock: ^Path_Lock) {
	posix.unlink(lock.path)
	posix.close(lock.fd)
}

// Removes the file at `path` only while it is still the socket `dev`/`ino`.
@(private)
unlink_if_same :: proc(path: string, dev, ino: u64) -> bool {
	st, ok := own_socket(path)
	if !ok || u64(st.st_dev) != dev || u64(st.st_ino) != ino do return false
	return posix.unlink(cstr(path)) == .OK
}

// The user id of the process at the other end of the connected socket `fd`
// is this user's (SO_PEERCRED, getpeereid): a socket in a directory another
// account controls could be theirs.
@(private)
peer_is_me :: proc(fd: posix.FD) -> bool {
	when ODIN_OS == .Linux {
		Ucred :: struct {
			pid: c.int,
			uid: c.uint,
			gid: c.uint,
		}
		SO_PEERCRED :: 17 // the same on every architecture Odin supports
		cred: Ucred
		n := posix.socklen_t(size_of(cred))
		if posix.getsockopt(fd, posix.SOL_SOCKET, posix.Sock_Option(SO_PEERCRED), &cred, &n) != .OK do return false
		return posix.uid_t(cred.uid) == posix.geteuid()
	} else {
		uid: posix.uid_t
		gid: posix.gid_t
		if getpeereid(c.int(fd), &uid, &gid) != 0 do return false
		return uid == posix.geteuid()
	}
}

when ODIN_OS != .Linux {
	@(private)
	foreign libc {
		getpeereid :: proc(fd: c.int, euid: ^posix.uid_t, egid: ^posix.gid_t) -> c.int ---
	}
}

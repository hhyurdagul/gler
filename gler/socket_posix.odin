#+build linux, darwin, freebsd, openbsd, netbsd
package gler

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"

// Local sockets and the files they sit at, as the control socket
// (control_socket.odin, control_path.odin, control_dial.odin) and the window's
// watcher (fd_watch.odin) use them; socket_windows.odin has the same
// procedures. Every socket is non-blocking and not inherited by child
// processes.
// Internal, all of it: may change in any release.

Socket :: posix.FD
NO_SOCKET :: Socket(-1)
@(private)
Socket_Error :: posix.Errno
Poll_Fd :: posix.pollfd

// Waits for `s` to be readable and/or writable; for neither, `s` is ignored.
// Internal: may change in any release.
poll_fd :: proc(s: Socket, read, write: bool) -> Poll_Fd {
	events: posix.Poll_Event
	if read do events += {.IN}
	if write do events += {.OUT}
	return {fd = s if events != {} else NO_SOCKET, events = events}
}

// A connection's hangup says that its peer closed it, not only that it is
// done sending (macOS reports that so too).
@(private)
HANGUP_IS_GONE :: ODIN_OS == .Linux

@(private)
Ready :: struct {
	read, write: bool,
	hangup:      bool, // the peer is gone; there may still be bytes to read
	failed:      bool,
}

// Internal: may change in any release.
poll_ready :: proc(p: Poll_Fd) -> Ready {
	r := p.revents
	return {.IN in r, .OUT in r, .HUP in r, .ERR in r || .NVAL in r}
}

// The number of ready entries, 0 after `timeout_ms` (-1 = forever), below 0
// when it failed or was interrupted.
// Internal: may change in any release.
socket_poll :: proc(fds: []Poll_Fd, timeout_ms: int) -> int {
	return int(posix.poll(raw_data(fds), posix.nfds_t(len(fds)), c.int(clamp(timeout_ms, -1, int(max(c.int))))))
}

// Why the last socket call of this thread failed.
@(private)
socket_error :: proc() -> Socket_Error {
	return posix.errno()
}

@(private)
socket_error_text :: proc(e: Socket_Error) -> string {
	return string(posix.strerror(e))
}

// The last send, receive or accept found nothing to do yet.
@(private)
would_block :: proc() -> bool {
	e := posix.errno()
	return e == .EAGAIN || e == .EWOULDBLOCK || e == .EINTR
}

// Bytes sent or received; 0 (receiving) when the peer is done sending, below
// 0 when it failed (`would_block`, `socket_error`).
// Internal: may change in any release.
socket_send :: proc(s: Socket, data: []u8) -> int {
	return int(posix.send(s, raw_data(data), c.size_t(len(data)), {.NOSIGNAL}))
}

// Internal: may change in any release.
socket_recv :: proc(s: Socket, buf: []u8) -> int {
	return int(posix.recv(s, raw_data(buf), len(buf), {}))
}

// Says that nothing more will be sent.
// Internal: may change in any release.
socket_end :: proc(s: Socket) {
	posix.shutdown(s, .WR)
}

// Internal: may change in any release.
socket_close :: proc(s: Socket) {
	posix.close(s)
}

// A new local stream socket, NO_SOCKET when it failed.
// Internal: may change in any release.
socket_open :: proc() -> Socket {
	s := posix.socket(.UNIX, .STREAM)
	if s < 0 do return NO_SOCKET
	set_nonblocking(s)
	no_sigpipe(s)
	return s
}

// `path` fits a socket's address.
@(private)
socket_path_fits :: proc(path: string) -> bool {
	_, ok := socket_address(path)
	return ok
}

// Makes the socket file at `path` (which must not exist yet).
// Internal: may change in any release.
socket_bind :: proc(s: Socket, path: string) -> bool {
	addr, ok := socket_address(path)
	// The mode of the file bind makes is the socket's on Linux: closed to
	// others from the start, without touching the path after.
	when ODIN_OS == .Linux do if posix.fchmod(s, {.IRUSR, .IWUSR}) != .OK do return false
	return ok && posix.bind(s, (^posix.sockaddr)(&addr), posix.socklen_t(size_of(addr))) == .OK
}

// Internal: may change in any release.
socket_listen :: proc(s: Socket, backlog: int) -> bool {
	return posix.listen(s, c.int(backlog)) == .OK
}

// The next pending connection, NO_SOCKET when there is none.
@(private)
socket_accept :: proc(s: Socket) -> Socket {
	peer := posix.accept(s, nil, nil)
	if peer < 0 do return NO_SOCKET
	set_nonblocking(peer)
	no_sigpipe(peer)
	return peer
}

@(private)
Connect_Result :: enum u8 {
	Done,
	Pending, // ready for writing once decided (`socket_connect_result`)
	Busy,    // the backlog is full: try again
	Refused, // the socket exists and nothing listens
	Gone,    // nothing is at the path
	Failed,
}

@(private)
socket_connect :: proc(s: Socket, path: string) -> (Connect_Result, Socket_Error) {
	addr, ok := socket_address(path)
	if !ok do return .Failed, .ENAMETOOLONG
	for posix.connect(s, (^posix.sockaddr)(&addr), posix.socklen_t(size_of(addr))) != .OK {
		if e := posix.errno(); e != .EINTR do return connect_result(e), e
	}
	return .Done, .NONE
}

// How a `Pending` connect ended.
@(private)
socket_connect_result :: proc(s: Socket, path: string) -> (Connect_Result, Socket_Error) {
	so: c.int
	n := posix.socklen_t(size_of(so))
	if posix.getsockopt(s, posix.SOL_SOCKET, .ERROR, &so, &n) != .OK do so = c.int(posix.errno())
	if so == 0 do return .Done, .NONE
	return connect_result(posix.Errno(so)), posix.Errno(so)
}

@(private = "file")
connect_result :: proc(e: posix.Errno) -> Connect_Result {
	if e == .EAGAIN || e == .EWOULDBLOCK do return .Busy
	#partial switch e {
	case .EINPROGRESS:      return .Pending
	case .ECONNREFUSED:     return .Refused
	case .ENOENT, .ENOTDIR: return .Gone
	}
	return .Failed
}

// Two connected ends: a byte sent to the second makes the first readable.
// Internal: may change in any release.
socket_pair :: proc() -> (pair: [2]Socket, ok: bool) {
	if posix.pipe(&pair) != .OK do return {}, false
	for end in pair do set_nonblocking(end)
	return pair, true
}

// Makes the first end of `pair` readable, from any thread. A pair too full
// for another byte is readable already.
// Internal: may change in any release.
pair_poke :: proc "contextless" (pair: [2]Socket) {
	poke := [1]u8{1}
	posix.write(pair[1], &poke[0], 1)
}

// Internal: may change in any release.
pair_drain :: proc(pair: [2]Socket) {
	buf: [64]u8
	for posix.read(pair[0], raw_data(buf[:]), len(buf)) > 0 {}
}

// The wake pair of the app that END_SIGNALS end (end_on_signals), and whether one came.
@(private = "file")
end_pair := [2]Socket{NO_SOCKET, NO_SOCKET}
@(private = "file")
end_came: bool
@(private = "file")
END_SIGNALS := [2]posix.Signal{.SIGINT, .SIGTERM}

// Ctrl+C and a plain `kill` end the windowless app `ui` as `quit` does: its on_quit
// saves what it has to, and its socket goes. (With a window SDL does this.) A
// second one ends it at once, as without this; one the app was started to
// ignore stays ignored.
@(private)
end_on_signals :: proc(ui: ^UI) {
	end_pair = ui.control.wake_pair
	for s in END_SIGNALS {
		act: posix.sigaction_t
		if posix.sigaction(s, nil, &act) != .OK || act.sa_handler == auto_cast posix.SIG_IGN do continue
		act = {sa_flags = {.RESETHAND}}
		act.sa_handler = proc "c" (_: posix.Signal) {
			was := posix.errno()
			sync.atomic_store(&end_came, true)
			pair_poke(end_pair)
			posix.errno(was)
		}
		posix.sigaction(s, &act, nil)
	}
}

// Undoes `end_on_signals` for `ui`, whose wake pair goes.
@(private)
signals_let_go :: proc(ui: ^UI) {
	if ui.control.wake_pair != end_pair do return
	for s in END_SIGNALS {
		act: posix.sigaction_t
		if posix.sigaction(s, nil, &act) == .OK && act.sa_handler == auto_cast posix.SIG_IGN do continue
		act = {}
		posix.sigaction(s, &act, nil) // SIG_DFL is 0
	}
	end_pair = {NO_SOCKET, NO_SOCKET}
}

@(private)
end_asked :: proc() -> bool {
	return sync.atomic_load(&end_came)
}

@(private)
set_nonblocking :: proc(fd: posix.FD) {
	flags := posix.fcntl(fd, .GETFL)
	posix.fcntl(fd, .SETFL, flags | transmute(c.int)posix.O_Flags{.NONBLOCK})
	posix.fcntl(fd, .SETFD, c.int(1)) // FD_CLOEXEC
}

// A send to a connected socket whose peer is gone fails with EPIPE instead of
// killing the process with SIGPIPE. Each send asks for that (MSG_NOSIGNAL),
// which older macOS releases do not know; there the socket's SO_NOSIGPIPE
// does it (every release has it).
@(private = "file")
no_sigpipe :: proc(fd: posix.FD) {
	when ODIN_OS == .Darwin {
		SO_NOSIGPIPE :: 0x1022
		on: c.int = 1
		posix.setsockopt(fd, posix.SOL_SOCKET, posix.Sock_Option(SO_NOSIGPIPE), &on, size_of(on))
	}
}

@(private = "file")
socket_address :: proc(path: string) -> (addr: posix.sockaddr_un, ok: bool) {
	if len(path) >= len(addr.sun_path) do return {}, false
	addr.sun_family = .UNIX
	for i in 0 ..< len(path) do addr.sun_path[i] = c.char(path[i])
	when ODIN_OS != .Linux do addr.sun_len = u8(size_of(addr))
	return addr, true
}

// --- The socket's file ---

// Which file a path names, whatever is done to the path later.
@(private)
File_Id :: struct {
	dev, ino: u64,
}

Path_Kind :: enum u8 {
	None,    // nothing there
	Socket,  // a socket of this user
	Foreign, // a socket of another user
	Other,   // a file, a directory, a link
	Unknown, // it cannot be looked at (`socket_error`)
}

// What is at `path`; no links are followed.
// Internal: may change in any release.
socket_file :: proc(path: string) -> (id: File_Id, kind: Path_Kind) {
	st: posix.stat_t
	if posix.lstat(cstr(path), &st) != .OK do return {}, .None if posix.errno() == .ENOENT else .Unknown
	id = {u64(st.st_dev), u64(st.st_ino)}
	if !posix.S_ISSOCK(st.st_mode) do return id, .Other
	return id, .Socket if st.st_uid == posix.geteuid() else .Foreign
}

@(private)
remove_socket_file :: proc(path: string) -> bool {
	return posix.unlink(cstr(path)) == .OK
}

// The directory of the default sockets, private to this user:
// $XDG_RUNTIME_DIR/gler, or without it <$TMPDIR | /tmp>/gler-<uid>. It is
// created 0700 and checked before use (`private_dir`).
@(private)
control_dir :: proc() -> string {
	if dir := os.get_env("XDG_RUNTIME_DIR", context.temp_allocator); dir != "" do return fmt.tprintf("%s/gler", strings.trim_right(dir, "/"))
	dir := strings.trim_right(os.get_env("TMPDIR", context.temp_allocator), "/")
	if dir == "" do dir = "/tmp"
	return fmt.tprintf("%s/gler-%d", dir, posix.geteuid())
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
// Internal: may change in any release.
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

// Closes the socket file `id` just bound at `path` to everyone but this
// user: only you can drive the app. "" when done, else why not. After bind,
// not umask around it: umask is process-wide and would strip permissions
// from files other threads create meanwhile. The default directory is closed
// to others, so nobody gets in before it. (Linux: socket_bind did it.) A link
// put at the path meanwhile is not followed.
@(private)
close_socket_file_to_others :: proc(path: string, id: File_Id) -> string {
	when ODIN_OS != .Linux do if posix.fchmodat(posix.AT_FDCWD, cstr(path), {.IRUSR, .IWUSR}, {.SYMLINK_NOFOLLOW}) != .OK do return fmt.tprintf("chmod: %s", posix.strerror())
	st: posix.stat_t
	if posix.lstat(cstr(path), &st) != .OK || (File_Id{u64(st.st_dev), u64(st.st_ino)}) != id do return "the socket was replaced while it was being set up"
	if st.st_mode & {.IRGRP, .IWGRP, .IROTH, .IWOTH} != {} do return "the socket is not private to this user"
	return ""
}

// The lock file of a socket path: an app holds it from before it binds the
// socket until it closed it, so a socket is dead only when its lock can be
// had. (Not when connecting is refused: macOS and Windows refuse a
// connection to a busy app, whose queue is full, as they do one to a dead
// socket.) A crash lets go of it. flock is per open file, so it also
// separates two apps of one process.
@(private)
Path_Lock :: struct {
	fd: posix.FD,
}

@(private = "file")
LOCK_SH :: 1
@(private = "file")
LOCK_EX :: 2
@(private = "file")
LOCK_NB :: 4

foreign import libc "system:c"

@(private = "file")
foreign libc {
	@(link_name = "flock")
	c_flock :: proc(fd: c.int, op: c.int) -> c.int ---
}

// Takes the lock of socket `path`, waiting up to `wait_ms`. The lock file
// (<path>.lock) is removed on release, so after locking it must still be the
// file at the path: else its holder released it between our open and lock.
@(private)
lock_path :: proc(path: string, wait_ms: int) -> (lock: Path_Lock, ok: bool) {
	lp := lock_file(path)
	deadline := monotonic_ms() + i64(wait_ms)
	for {
		fd := posix.open(lp, {.CREAT, .RDWR, .NOFOLLOW, .CLOEXEC}, {.IRUSR, .IWUSR})
		if fd < 0 do return {}, false
		if c_flock(c.int(fd), LOCK_EX | LOCK_NB) == 0 {
			held, linked: posix.stat_t
			if posix.fstat(fd, &held) == .OK && posix.lstat(lp, &linked) == .OK && held.st_ino == linked.st_ino && held.st_dev == linked.st_dev {
				// A lock is empty: anything else has the name by chance
				// (`--control flake` in a project with a flake.lock).
				if held.st_size == 0 do return {fd}, true
				posix.close(fd)
				return {}, false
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
unlock_path :: proc(lock: ^Path_Lock, path: string) {
	posix.unlink(lock_file(path))
	posix.close(lock.fd)
}

@(private = "file")
lock_file :: proc(path: string) -> cstring {
	return cstr(strings.concatenate({path, ".lock"}, context.temp_allocator))
}

// Whether someone holds the lock of socket `path` now.
@(private)
path_locked :: proc(path: string) -> bool {
	fd := posix.open(lock_file(path), {.NOFOLLOW, .CLOEXEC})
	if fd < 0 do return false
	defer posix.close(fd)
	return c_flock(c.int(fd), LOCK_SH | LOCK_NB) != 0 && would_block()
}

// The user id of the process at the other end of the connected socket `fd`
// is this user's (SO_PEERCRED, getpeereid): a socket in a directory another
// account controls could be theirs.
@(private)
peer_is_me :: proc(fd: Socket) -> bool {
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
		// On Android the computer that debugs it asks, through adb: the shell's
		// user, or root. (Apps have users of their own.)
		when ODIN_PLATFORM_SUBTARGET == .Android do if cred.uid == 2000 || cred.uid == 0 do return true
		return posix.uid_t(cred.uid) == posix.geteuid()
	} else {
		uid: posix.uid_t
		gid: posix.gid_t
		if getpeereid(c.int(fd), &uid, &gid) != 0 do return false
		return uid == posix.geteuid()
	}
}

when ODIN_OS != .Linux {
	@(private = "file")
	foreign libc {
		getpeereid :: proc(fd: c.int, euid: ^posix.uid_t, egid: ^posix.gid_t) -> c.int ---
	}
}

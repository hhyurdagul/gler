#+build windows
package gler

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import win "core:sys/windows"

// Local sockets and the files they sit at, as socket_posix.odin has them:
// Windows 10 (1803) and later have Unix sockets too, through Winsock.
// Internal, all of it: may change in any release.

Socket :: win.SOCKET
NO_SOCKET :: win.INVALID_SOCKET
@(private)
Socket_Error :: distinct c.int // a WSAE* code
Poll_Fd :: win.WSA_POLLFD

@(private = "file")
AF_UNIX :: 1

@(private = "file")
sockaddr_un :: struct {
	sun_family: u16,
	sun_path:   [108]u8,
}

@(private = "file")
winsock: sync.Once

@(private = "file")
start_winsock :: proc() {
	sync.once_do(&winsock, proc() {
		data: win.WSADATA
		win.WSAStartup(0x0202, &data)
	})
}

// Internal: may change in any release.
poll_fd :: proc(s: Socket, read, write: bool) -> Poll_Fd {
	events: c.short
	if read do events |= win.POLLIN
	if write do events |= win.POLLOUT
	return {fd = s if events != 0 else NO_SOCKET, events = events}
}

@(private)
HANGUP_IS_GONE :: false

@(private)
Ready :: struct {
	read, write: bool,
	hangup:      bool,
	failed:      bool,
}

// Internal: may change in any release.
poll_ready :: proc(p: Poll_Fd) -> Ready {
	r := p.revents
	return {r & win.POLLIN != 0, r & win.POLLOUT != 0, r & win.POLLHUP != 0, r & (win.POLLERR | win.POLLNVAL) != 0}
}

// Internal: may change in any release.
socket_poll :: proc(fds: []Poll_Fd, timeout_ms: int) -> int {
	return int(win.WSAPoll(raw_data(fds), c.ulong(len(fds)), c.int(clamp(timeout_ms, -1, int(max(c.int))))))
}

@(private)
socket_error :: proc() -> Socket_Error {
	return Socket_Error(win.WSAGetLastError())
}

@(private)
socket_error_text :: proc(e: Socket_Error) -> string {
	return fmt.tprintf("Windows error %d", c.int(e))
}

@(private)
would_block :: proc() -> bool {
	return socket_error() == win.WSAEWOULDBLOCK
}

// Internal: may change in any release.
socket_send :: proc(s: Socket, data: []u8) -> int {
	return int(win.send(s, raw_data(data), c.int(min(len(data), int(max(c.int)))), 0))
}

// Internal: may change in any release.
socket_recv :: proc(s: Socket, buf: []u8) -> int {
	return int(win.recv(s, raw_data(buf), c.int(min(len(buf), int(max(c.int)))), 0))
}

// Internal: may change in any release.
socket_end :: proc(s: Socket) {
	win.shutdown(s, win.SD_SEND)
}

// Internal: may change in any release.
socket_close :: proc(s: Socket) {
	win.closesocket(s)
}

// Internal: may change in any release.
socket_open :: proc() -> Socket {
	start_winsock()
	s := win.socket(AF_UNIX, win.SOCK_STREAM, 0)
	if s != NO_SOCKET do own_and_unblock(s)
	return s
}

@(private = "file")
own_and_unblock :: proc(s: Socket) {
	on: c.ulong = 1
	win.ioctlsocket(s, transmute(c.long)win.FIONBIO, &on)
	win.SetHandleInformation(win.HANDLE(s), win.HANDLE_FLAG_INHERIT, 0)
}

@(private = "file")
socket_address :: proc(path: string) -> (addr: sockaddr_un, ok: bool) {
	if len(path) >= len(addr.sun_path) do return {}, false
	addr.sun_family = AF_UNIX
	copy(addr.sun_path[:], path)
	return addr, true
}

@(private)
socket_path_fits :: proc(path: string) -> bool {
	_, ok := socket_address(path)
	return ok
}

// Internal: may change in any release.
socket_bind :: proc(s: Socket, path: string) -> bool {
	addr, ok := socket_address(path)
	return ok && win.bind(s, (^win.SOCKADDR_STORAGE_LH)(&addr), size_of(addr)) == 0
}

// Internal: may change in any release.
socket_listen :: proc(s: Socket, backlog: int) -> bool {
	return win.listen(s, c.int(backlog)) == 0
}

@(private)
socket_accept :: proc(s: Socket) -> Socket {
	peer := win.accept(s, nil, nil)
	if peer != NO_SOCKET do own_and_unblock(peer)
	return peer
}

@(private)
Connect_Result :: enum u8 {
	Done,
	Pending,
	Busy,
	Refused,
	Gone,
	Failed,
}

@(private)
socket_connect :: proc(s: Socket, path: string) -> (Connect_Result, Socket_Error) {
	addr, ok := socket_address(path)
	if !ok do return .Failed, win.WSAEINVAL
	if win.connect(s, (^win.SOCKADDR_STORAGE_LH)(&addr), size_of(addr)) == 0 do return .Done, 0
	e := socket_error()
	return connect_result(e, path), e
}

@(private)
socket_connect_result :: proc(s: Socket, path: string) -> (Connect_Result, Socket_Error) {
	so: c.int
	n := c.int(size_of(so))
	if win.getsockopt(s, win.SOL_SOCKET, win.SO_ERROR, ([^]c.char)(&so), &n) != 0 do so = c.int(socket_error())
	if so == 0 do return .Done, 0
	return connect_result(Socket_Error(so), path), Socket_Error(so)
}

// Windows refuses a connection to a path with nothing at it as it does one
// nobody listens on.
@(private = "file")
connect_result :: proc(e: Socket_Error, path: string) -> Connect_Result {
	switch e {
	case win.WSAEWOULDBLOCK, win.WSAEINPROGRESS: return .Pending
	case win.WSAENOBUFS: return .Busy // the backlog is full
	case win.WSAECONNREFUSED:
		_, kind := socket_file(path)
		return .Gone if kind == .None else .Refused
	}
	return .Failed
}

// WSAPoll takes sockets only, so the pair is one UDP socket on the loopback
// address connected to itself: it takes datagrams from no one else.
// Internal: may change in any release.
socket_pair :: proc() -> (pair: [2]Socket, ok: bool) {
	start_winsock()
	s := win.socket(win.AF_INET, win.SOCK_DGRAM, win.IPPROTO_UDP)
	if s == NO_SOCKET do return {}, false
	own_and_unblock(s)
	addr := win.sockaddr_in{sin_family = u16(win.AF_INET)}
	addr.sin_addr.s_addr = transmute(u32)[4]u8{127, 0, 0, 1}
	n := c.int(size_of(addr))
	at := (^win.SOCKADDR_STORAGE_LH)(&addr)
	if win.bind(s, at, n) != 0 || win.getsockname(s, at, &n) != 0 || win.connect(s, at, n) != 0 {
		win.closesocket(s)
		return {}, false
	}
	return {s, NO_SOCKET}, true
}

// Internal: may change in any release.
pair_poke :: proc "contextless" (pair: [2]Socket) {
	poke := [1]u8{1}
	win.send(pair[0], &poke[0], 1, 0)
}

// Internal: may change in any release.
pair_drain :: proc(pair: [2]Socket) {
	buf: [64]u8
	for win.recv(pair[0], raw_data(buf[:]), len(buf), 0) > 0 {}
}

// (A console's Ctrl+C ends a windowless app at once here.)
@(private)
end_on_signals :: proc(ui: ^UI) {}
@(private)
signals_let_go :: proc(ui: ^UI) {}
@(private)
end_asked :: proc() -> bool {return false}

// --- The socket's file ---

@(private)
File_Id :: struct {
	dev, ino: u64,
}

Path_Kind :: enum u8 {
	None,
	Socket,
	Foreign, // never: who listens is checked on the connection (`peer_is_me`)
	Other,
	Unknown,
}

@(private = "file")
wide :: proc(s: string) -> win.wstring {
	return win.utf8_to_wstring(s, context.temp_allocator)
}

// Internal: may change in any release.
socket_file :: proc(path: string) -> (id: File_Id, kind: Path_Kind) {
	IO_REPARSE_TAG_AF_UNIX :: 0x80000023
	h := win.CreateFileW(wide(path), 0, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil, win.OPEN_EXISTING, win.FILE_FLAG_OPEN_REPARSE_POINT | win.FILE_FLAG_BACKUP_SEMANTICS, nil)
	if h == win.INVALID_HANDLE_VALUE {
		e := win.GetLastError()
		return {}, .None if e == win.ERROR_FILE_NOT_FOUND || e == win.ERROR_PATH_NOT_FOUND else .Unknown
	}
	defer win.CloseHandle(h)
	info: win.BY_HANDLE_FILE_INFORMATION
	tag: win.FILE_ATTRIBUTE_TAG_INFO
	if !win.GetFileInformationByHandle(h, &info) || !win.GetFileInformationByHandleEx(h, .FileAttributeTagInfo, &tag, size_of(tag)) do return {}, .Unknown
	id = {u64(info.dwVolumeSerialNumber), u64(info.nFileIndexHigh) << 32 | u64(info.nFileIndexLow)}
	return id, .Socket if tag.ReparseTag == IO_REPARSE_TAG_AF_UNIX else .Other
}

@(private)
remove_socket_file :: proc(path: string) -> bool {
	return bool(win.DeleteFileW(wide(path)))
}

// The directory of the default sockets: %LOCALAPPDATA%\gler, which Windows
// closes to other users (but administrators).
@(private)
control_dir :: proc() -> string {
	base := os.get_env("LOCALAPPDATA", context.temp_allocator)
	if base == "" do base, _ = os.temp_directory(context.temp_allocator)
	return fmt.tprintf("%s\\gler", strings.trim_right(base, "\\/"))
}

// `dir` exists and is a real directory; "" when it is, else why not. With
// `create` a missing one is made, as private as the directory it is in.
// Internal: may change in any release.
private_dir :: proc(dir: string, create: bool) -> string {
	if create && !win.CreateDirectoryW(wide(dir), nil) && win.GetLastError() != win.ERROR_ALREADY_EXISTS {
		return fmt.tprintf("cannot create %s: Windows error %d", dir, win.GetLastError())
	}
	attributes := win.GetFileAttributesW(wide(dir))
	if attributes == win.INVALID_FILE_ATTRIBUTES do return fmt.tprintf("cannot use %s: Windows error %d", dir, win.GetLastError())
	if attributes & win.FILE_ATTRIBUTE_DIRECTORY == 0 || attributes & win.FILE_ATTRIBUTE_REPARSE_POINT != 0 {
		return fmt.tprintf("%s is not a directory (a link?); refusing to use it", dir)
	}
	return ""
}

// The file has its directory's permissions, and `peer_is_me` turns away what
// other users send.
@(private)
close_socket_file_to_others :: proc(path: string, id: File_Id) -> string {
	if at, _ := socket_file(path); at != id do return "the socket was replaced while it was being set up"
	return ""
}

// The lock file of a path (what it is for: socket_posix.odin), open for this
// process alone; Windows removes it when it is closed, also by a crash.
@(private)
Path_Lock :: struct {
	file: win.HANDLE,
}

@(private)
lock_path :: proc(path: string, wait_ms: int) -> (lock: Path_Lock, ok: bool) {
	lp := wide(strings.concatenate({path, ".lock"}, context.temp_allocator))
	// A lock is empty: anything else has the name by chance, and would be deleted.
	info: win.WIN32_FILE_ATTRIBUTE_DATA
	if win.GetFileAttributesExW(lp, win.GetFileExInfoStandard, &info) && (info.nFileSizeLow != 0 || info.nFileSizeHigh != 0) do return {}, false
	deadline := monotonic_ms() + i64(wait_ms)
	for {
		h := win.CreateFileW(lp, win.GENERIC_READ | win.GENERIC_WRITE, 0, nil, win.OPEN_ALWAYS, win.FILE_FLAG_DELETE_ON_CLOSE, nil)
		if h != win.INVALID_HANDLE_VALUE do return {h}, true
		// Held by someone (a sharing violation), or just being removed.
		if e := win.GetLastError(); e != win.ERROR_SHARING_VIOLATION && e != win.ERROR_ACCESS_DENIED do return {}, false
		if monotonic_ms() >= deadline do return {}, false
		sleep_ms(2)
	}
}

@(private)
unlock_path :: proc(lock: ^Path_Lock, path: string) {
	win.CloseHandle(lock.file)
}

@(private)
path_locked :: proc(path: string) -> bool {
	h := win.CreateFileW(wide(strings.concatenate({path, ".lock"}, context.temp_allocator)), win.GENERIC_READ, 0, nil, win.OPEN_EXISTING, 0, nil)
	if h != win.INVALID_HANDLE_VALUE {
		win.CloseHandle(h)
		return false
	}
	e := win.GetLastError()
	return e == win.ERROR_SHARING_VIOLATION || e == win.ERROR_ACCESS_DENIED
}

foreign import advapi32 "system:Advapi32.lib"

@(private = "file", default_calling_convention = "system")
foreign advapi32 {
	EqualSid :: proc(a, b: rawptr) -> win.BOOL ---
}

// The process at the other end of the connected socket runs as this user.
@(private)
peer_is_me :: proc(s: Socket) -> bool {
	SIO_AF_UNIX_GETPEERPID :: 0x58000100
	pid, n: win.DWORD
	if win.WSAIoctl(s, SIO_AF_UNIX_GETPEERPID, nil, 0, &pid, size_of(pid), &n, nil, nil) != 0 do return false
	if pid == win.GetCurrentProcessId() do return true
	peer := win.OpenProcess(win.PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
	if peer == nil do return false
	defer win.CloseHandle(peer)
	mine, theirs: Token_User
	return token_user(win.GetCurrentProcess(), &mine) && token_user(peer, &theirs) && bool(EqualSid(mine.user.User.Sid, theirs.user.User.Sid))
}

// A process's user; its SID follows in the same buffer.
@(private = "file")
Token_User :: struct #raw_union {
	user:  win.TOKEN_USER,
	bytes: [256]u8,
}

@(private = "file")
token_user :: proc(process: win.HANDLE, out: ^Token_User) -> bool {
	token: win.HANDLE
	if !win.OpenProcessToken(process, win.TOKEN_QUERY, &token) do return false
	defer win.CloseHandle(token)
	n: win.DWORD
	return bool(win.GetTokenInformation(token, .TokenUser, out, size_of(out^), &n))
}

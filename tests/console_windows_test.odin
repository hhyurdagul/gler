#+build windows
package skald_tests

import "core:fmt"
import "core:os"
import "core:strings"
import win "core:sys/windows"
import "core:testing"
import sk "../skald"

foreign import console_kernel32 "system:Kernel32.lib"

@(default_calling_convention = "system")
foreign console_kernel32 {
	GetConsoleProcessList :: proc(list: ^win.DWORD, n: win.DWORD) -> win.DWORD ---
	SetStdHandle :: proc(id: win.DWORD, handle: win.HANDLE) -> win.BOOL ---
}

// Says how many programs are on its console, 0 when it has none, and whether
// what it prints to stderr, the console's before, still goes there.
console_app :: proc(window: bool) {
	console, err := os.open("CONOUT$", {.Read, .Write})
	if err != nil do fmt.println("no console to begin with:", err)
	os.stderr = console
	SetStdHandle(win.STD_ERROR_HANDLE, win.HANDLE(os.fd(console)))
	ui, why := sk.try_create({title = "Console", no_window = !window, gpu = .Off, titlebar = .System, ignore_args = true, no_control = true, no_system_fonts = true})
	if ui == nil do fmt.println("no UI:", why)
	fmt.eprintln("said")
	list: [4]win.DWORD
	fmt.printfln("console of %d, stderr %s", GetConsoleProcessList(&list[0], len(list)), "kept" if os.stderr == console && win.GetStdHandle(win.STD_ERROR_HANDLE) == win.HANDLE(os.fd(console)) else "let go")
	if ui != nil do sk.destroy(ui)
}

// Starts a window app on its own console, as a shell does.
console_shell :: proc() {
	exe, _ := os.get_executable_path(context.temp_allocator)
	_ = os.set_env("SKALD_TEST_APP", "window")
	app, err := os.process_start({command = {exe}, stdout = os.stdout})
	if err != nil do fmt.println("cannot start:", err)
	_, _ = os.process_wait(app)
}

// An app started by a double click gets a console of its own: it lets that go
// when it opens a window, and keeps it when it opens none (its output is what
// it is run for). One started from a terminal shares the shell's, and keeps it.
@(test)
windows_app_lets_its_own_console_go :: proc(t: ^testing.T) {
	start :: proc(t: ^testing.T, mode: string) -> string {
		r, w, _ := os.pipe()
		defer os.close(r)
		exe, _ := os.get_executable_path(context.temp_allocator)
		// (Its environment is ours with the mode in it: set for the moment.)
		_ = os.set_env("SKALD_TEST_APP", mode)
		info: win.PROCESS_INFORMATION
		startup := win.STARTUPINFOW{cb = size_of(win.STARTUPINFOW), dwFlags = win.STARTF_USESTDHANDLES | win.STARTF_USESHOWWINDOW, wShowWindow = u16(win.SW_HIDE), hStdOutput = win.HANDLE(os.fd(w))}
		ok := win.CreateProcessW(nil, win.utf8_to_wstring(fmt.tprintf("\"%s\"", exe), context.temp_allocator), nil, nil, true, win.CREATE_NEW_CONSOLE, nil, nil, &startup, &info)
		_ = os.unset_env("SKALD_TEST_APP")
		os.close(w)
		if !testing.expectf(t, bool(ok), "cannot start it: %d", win.GetLastError()) do return ""
		defer {
			win.WaitForSingleObject(info.hProcess, 20_000)
			win.CloseHandle(info.hProcess)
			win.CloseHandle(info.hThread)
		}
		out := make([dynamic]u8, context.temp_allocator)
		for {
			buf: [256]u8
			n, err := os.read(r, buf[:])
			if n <= 0 || err != nil do break
			append(&out, ..buf[:n])
		}
		return strings.trim_space(string(out[:]))
	}
	testing.expect_value(t, start(t, "window"), "console of 0, stderr let go")
	testing.expect_value(t, start(t, "windowless"), "console of 1, stderr kept")
	testing.expect_value(t, start(t, "shell"), "console of 2, stderr kept")
}

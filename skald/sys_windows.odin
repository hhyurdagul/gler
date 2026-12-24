#+build windows
package skald

import "core:os"
import win "core:sys/windows"

// Windows gives a program 1 MB of stack, a quarter or less of what others
// do: text, styles and trees nest deeper than that. 8 MB, as on Linux, for
// the main thread and for the app's own; only what is used takes memory.
@(require, extra_linker_flags = "/STACK:8388608")
foreign import kernel32_stack "system:Kernel32.lib"

foreign import kernel32_console "system:Kernel32.lib"

@(private, default_calling_convention = "system")
foreign kernel32_console {
	GetConsoleProcessList :: proc(list: ^win.DWORD, n: win.DWORD) -> win.DWORD ---
	SetStdHandle :: proc(id: win.DWORD, handle: win.HANDLE) -> win.BOOL ---
	IsDebuggerPresent :: proc() -> win.BOOL ---
}

// Lets go of the console that Windows opened for this program alone (a double
// click in Explorer): an app that opens a window has no use for a second,
// empty one. Started in a terminal the console is the shell's too, and stays,
// as it does under a debugger, which shows it.
//
// (Apps are console programs, since `run`, `ctl` and `--headless` print to
// the terminal that waits for them, which a Windows subsystem's program
// cannot. With the manifest of tools/windows.rc Windows 11 24H2 and later
// open no console to begin with.)
@(private)
sys_console_let_go :: proc() {
	list: [2]win.DWORD
	if GetConsoleProcessList(&list[0], len(list)) != 1 || IsDebuggerPresent() do return
	// What prints to the console prints nowhere from here on: its handles
	// go, and the next file opened may get their numbers.
	nowhere :: proc(id: win.DWORD, file: ^^os.File) {
		mode: win.DWORD
		if !win.GetConsoleMode(win.GetStdHandle(id), &mode) do return // a file or a pipe
		null, err := os.open("NUL", {.Read, .Write})
		if err != nil do return
		file^ = null
		SetStdHandle(id, win.HANDLE(os.fd(null)))
	}
	nowhere(win.STD_INPUT_HANDLE, &os.stdin)
	nowhere(win.STD_OUTPUT_HANDLE, &os.stdout)
	nowhere(win.STD_ERROR_HANDLE, &os.stderr)
	win.FreeConsole()
}

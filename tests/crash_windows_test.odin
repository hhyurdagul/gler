#+build windows
package skald_tests

import "base:runtime"
import "core:debug/trace"
import "core:fmt"
import "core:sync"
import win "core:sys/windows"

// Windows ends a crashed process without a word: print where it crashed.
// (The test runner then fails the test, or the process ends, as without it.)
@(init)
print_crashes :: proc "contextless" () {
	win.AddVectoredExceptionHandler(1, proc "system" (info: ^win.EXCEPTION_POINTERS) -> win.LONG {
		@(static) once: bool
		record := info.ExceptionRecord
		if record.ExceptionCode != win.EXCEPTION_ACCESS_VIOLATION && record.ExceptionCode != win.EXCEPTION_STACK_OVERFLOW do return win.EXCEPTION_CONTINUE_SEARCH
		if sync.atomic_exchange(&once, true) do return win.EXCEPTION_CONTINUE_SEARCH
		context = runtime.default_context()
		memory: win.MEMORY_BASIC_INFORMATION // of the code: it belongs to a program or DLL
		win.VirtualQuery(record.ExceptionAddress, &memory, size_of(memory))
		name: [win.MAX_PATH]u16
		win.GetModuleFileNameW(win.HMODULE(memory.AllocationBase), &name[0], len(name))
		at, _ := win.wstring_to_utf8(win.wstring(&name[0]), -1)
		frames: [48]trace.Capture_Entry
		n := trace.capture_fill(frames[:])
		fmt.eprintfln("crash %x in %s at %v, address %v:", record.ExceptionCode, at, record.ExceptionAddress, record.ExceptionInformation[1])
		locations, _ := trace.resolve(trace.Capture(frames[:n]))
		for l in locations do fmt.eprintfln("  %s (%s:%d)", l.procedure, l.file_path, l.line)
		return win.EXCEPTION_CONTINUE_SEARCH
	})
}

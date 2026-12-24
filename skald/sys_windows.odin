#+build windows
package skald

// Windows gives a program 1 MB of stack, a quarter or less of what others
// do: text, styles and trees nest deeper than that. 8 MB, as on Linux, for
// the main thread and for the app's own; only what is used takes memory.
@(require, extra_linker_flags = "/STACK:8388608")
foreign import kernel32_stack "system:Kernel32.lib"

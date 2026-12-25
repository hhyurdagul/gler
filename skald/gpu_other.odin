#+build !linux:default
package skald

// Only measured on Linux so far, where loading every Vulkan driver wakes a
// sleeping discrete GPU. Revisit when macOS and Windows startup is measured.

@(private)
gpu_limit_drivers :: proc() -> bool {
	return false
}

@(private)
gpu_unlimit_drivers :: proc() {}

// GPU memory is read from the Linux kernel only (gpu_linux.odin).
@(private)
gpu_memory_kib :: proc() -> int {
	return 0
}

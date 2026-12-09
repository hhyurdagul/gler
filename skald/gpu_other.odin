#+build !linux
package skald

// Only measured on Linux so far, where loading every Vulkan driver wakes a
// sleeping discrete GPU. Revisit when macOS and Windows startup is measured.

@(private)
gpu_limit_drivers :: proc() -> bool {
	return false
}

@(private)
gpu_unlimit_drivers :: proc() {}

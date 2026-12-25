#+build linux:default
package skald

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

// Creating a Vulkan instance loads every installed driver, and loading a
// discrete GPU's driver (NVIDIA, a hybrid laptop's AMD card) wakes that GPU
// from runtime suspend: about 2 s. The software driver (lavapipe) brings
// LLVM with it: 25 MB resident. For Gpu_Preference.Low_Power the loader is
// limited to the driver of the GPU that drives the display (`boot_vga`).
// The loader reads that from the environment only, and changing the
// environment is unsafe while another thread may read it (getenv takes no
// lock: a setenv that grows the environment frees the array a getenv is
// reading), so it is changed only while the process has one thread, and set
// back before it has more: a window's start (window_open). A GPU started
// later (after a lost device, `render_gpu`) loads every driver.

@(private = "file")
DRIVER_SELECT :: "VK_LOADER_DRIVERS_SELECT"

// Limits the Vulkan loader's drivers until `gpu_unlimit_drivers`. Changes
// nothing and returns false when the process has more than one thread, the
// user chose the drivers through the loader's variables, or the display GPU
// is not Intel or AMD. Drivers the user only disabled
// (VK_LOADER_DRIVERS_DISABLE, e.g. `*nvidia*` to keep a discrete GPU asleep)
// stay disabled: the loader applies both filters.
@(private)
gpu_limit_drivers :: proc() -> bool {
	if !only_thread() do return false
	for name in ([]string{DRIVER_SELECT, "VK_DRIVER_FILES", "VK_ICD_FILENAMES", "VK_ADD_DRIVER_FILES"}) {
		if _, set := os.lookup_env(name, context.temp_allocator); set do return false
	}
	for card in 0 ..< 16 {
		boot, err := os.read_entire_file(fmt.tprintf("/sys/class/drm/card%d/device/boot_vga", card), context.temp_allocator)
		if err != nil || strings.trim_space(string(boot)) != "1" do continue
		vendor, _ := os.read_entire_file(fmt.tprintf("/sys/class/drm/card%d/device/vendor", card), context.temp_allocator)
		globs: string
		switch strings.trim_space(string(vendor)) {
		case "0x8086": globs = "*intel*"
		case "0x1002": globs = "*radeon*,*amd*"
		case:          return false
		}
		return os.set_env(DRIVER_SELECT, globs) == nil
	}
	return false
}

@(private)
gpu_unlimit_drivers :: proc() {
	os.unset_env(DRIVER_SELECT)
}

// Whether this is the process's only thread (Linux: /proc/self/status).
@(private)
only_thread :: proc() -> bool {
	status, err := os.read_entire_file("/proc/self/status", context.temp_allocator)
	if err != nil do return false
	s := string(status)
	for line in strings.split_lines_iterator(&s) {
		if strings.has_prefix(line, "Threads:") do return strings.trim_space(line[len("Threads:"):]) == "1"
	}
	return false
}

// The GPU memory the process holds, in KiB, as the kernel's DRM drivers
// report it per client in /proc/self/fdinfo (i915, xe, amdgpu, msm and
// others): the sum of each client's `drm-total-<region>` lines (system
// memory, VRAM, stolen memory), a client counted once however many fds of it
// are open. 0 when no open GPU reports it (NVIDIA's driver, kernels before
// 6.5). Read only when `perf` asks.
@(private)
gpu_memory_kib :: proc() -> int {
	dir, err := os.open("/proc/self/fd")
	if err != nil do return 0
	defer os.close(dir)
	fds, _ := os.read_dir(dir, -1, context.temp_allocator)
	seen := make([dynamic]string, context.temp_allocator)
	total := 0
	files: for fd in fds {
		target, _ := os.read_link(fmt.tprintf("/proc/self/fd/%s", fd.name), context.temp_allocator)
		if !strings.has_prefix(target, "/dev/dri/") do continue
		data, _ := os.read_entire_file(fmt.tprintf("/proc/self/fdinfo/%s", fd.name), context.temp_allocator)
		s := string(data)
		client, kib := "", 0
		for line in strings.split_lines_iterator(&s) {
			key, _, value := strings.partition(line, ":")
			value = strings.trim_space(value)
			if key == "drm-client-id" {
				for c in seen do if c == value do continue files
				client = value
			} else if strings.has_prefix(key, "drm-total-") {
				number, _, unit := strings.partition(value, " ")
				n, _ := strconv.parse_int(number)
				switch unit {
				case "":    n /= 1024 // bytes
				case "MiB": n *= 1024
				case "GiB": n *= 1024 * 1024
				}
				kib += n
			}
		}
		if client != "" do append(&seen, client)
		total += kib
	}
	return total
}

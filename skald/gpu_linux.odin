#+build linux
package skald

import "core:fmt"
import "core:os"
import "core:strings"

// Creating a Vulkan instance loads every installed driver, and loading a
// discrete GPU's driver (NVIDIA, a hybrid laptop's AMD card) wakes that GPU
// from runtime suspend: about 2 s. The software driver (lavapipe) brings
// LLVM with it: 25 MB resident. For Gpu_Preference.Low_Power the loader is
// limited to the driver of the GPU that drives the display (`boot_vga`).

@(private = "file")
DRIVER_SELECT :: "VK_LOADER_DRIVERS_SELECT"

// Limits the Vulkan loader's drivers until `gpu_unlimit_drivers`. Changes
// nothing and returns false when the user chose the drivers through the
// loader's variables, or the display GPU is not Intel or AMD. Drivers the
// user only disabled (VK_LOADER_DRIVERS_DISABLE, e.g. `*nvidia*` to keep a
// discrete GPU asleep) stay disabled: the loader applies both filters.
@(private)
gpu_limit_drivers :: proc() -> bool {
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

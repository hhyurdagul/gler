#+build !linux
package skald_fuzz

import "core:os"

take_input :: proc(path: string, data: []u8) {
	_ = os.write_entire_file(path, data)
}

drop_input :: proc(path: string) {
	_ = os.remove(path)
}

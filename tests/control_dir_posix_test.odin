#+build linux, darwin
package gler_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "../gler"

@(test)
control_dir_must_be_ours_and_closed_to_others :: proc(t: ^testing.T) {
	base := socket_test_dir("ctl4")
	defer os.remove_all(base)
	testing.expect_value(t, gler.private_dir(base, false), "")

	// Created on demand, closed to others.
	made := fmt.tprintf("%s/made", base)
	testing.expect_value(t, gler.private_dir(made, false) != "", true)
	testing.expect_value(t, gler.private_dir(made, true), "")
	testing.expect_value(t, gler.private_dir(made, false), "")
	st: posix.stat_t
	posix.lstat(strings.clone_to_cstring(made, context.temp_allocator), &st)
	testing.expect(t, st.st_mode & {.IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH} == {})

	// Open to others (another account could rename sockets in it): refused.
	open := fmt.tprintf("%s/open", base)
	posix.mkdir(strings.clone_to_cstring(open, context.temp_allocator), {.IRUSR, .IWUSR, .IXUSR, .IRGRP, .IXGRP, .IROTH, .IXOTH})
	posix.chmod(strings.clone_to_cstring(open, context.temp_allocator), {.IRUSR, .IWUSR, .IXUSR, .IRGRP, .IXGRP, .IROTH, .IXOTH})
	testing.expect(t, strings.contains(gler.private_dir(open, true), "accessible to other users"))

	// A link (it could point into someone else's directory) or a file: refused.
	link := fmt.tprintf("%s/link", base)
	testing.expect_value(t, os.symlink(made, link), nil)
	testing.expect(t, strings.contains(gler.private_dir(link, true), "not a directory"))
	file := fmt.tprintf("%s/file", base)
	testing.expect_value(t, os.write_entire_file(file, "x"), nil)
	testing.expect(t, strings.contains(gler.private_dir(file, true), "not a directory"))
}

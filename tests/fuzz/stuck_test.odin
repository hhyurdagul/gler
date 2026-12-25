#+build linux
package skald_fuzz

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:sync"
import "core:sys/linux"
import "core:thread"
import "core:time"

// A worker that stays on one input this long says which, and where in the code
// it is (`eu-stack`, in the `ci` shell): such a hang may not come again.
STUCK_AFTER :: 30 * time.Second

@(private = "file")
Work :: struct {
	thread:   int, // atomic: the worker's, 0 for none
	since:    i64, // atomic: ns, when it took its input; 0 for none, or told already
	path:     [256]u8,
	path_len: int,
}
@(private = "file")
works: [64]Work
@(private = "file")
watching: sync.Once
@(private = "file", thread_local)
mine: ^Work

// Keeps the input a worker takes up in the file `path`: still there after a
// crash or a hang.
take_input :: proc(path: string, data: []u8) {
	_ = os.write_entire_file(path, data)
	if mine == nil {
		sync.once_do(&watching, proc() {
			PR_SET_PTRACER, ANY :: 0x59616d61, ~uint(0)
			_ = linux.prctl(PR_SET_PTRACER, ANY, 0, 0, 0) // (eu-stack, a child, may look into this process)
			context = runtime.default_context()
			thread.create_and_start(watch, self_cleanup = true)
		})
		tid := int(linux.gettid())
		for &w in works do if _, free := intrinsics.atomic_compare_exchange_strong(&w.thread, 0, tid); free {
			mine = &w
			break
		}
		if mine == nil do return
	}
	intrinsics.atomic_store(&mine.since, 0)
	mine.path_len = copy(mine.path[:], path)
	intrinsics.atomic_store(&mine.since, time.now()._nsec)
}

// The worker is through: nothing to keep.
drop_input :: proc(path: string) {
	if mine != nil do intrinsics.atomic_store(&mine.since, 0)
	_ = os.remove(path)
}

@(private = "file")
watch :: proc() {
	for {
		time.sleep(2 * time.Second)
		for &w in works {
			tid, since := intrinsics.atomic_load(&w.thread), intrinsics.atomic_load(&w.since)
			if tid == 0 || since == 0 || time.now()._nsec - since < i64(STUCK_AFTER) do continue
			intrinsics.atomic_store(&w.since, 0)
			path := string(w.path[:w.path_len])
			data, _ := os.read_entire_file(path, context.temp_allocator)
			_, stack, said, err := os.process_exec({command = {"eu-stack", "-1", "-p", fmt.tprint(tid)}}, context.temp_allocator)
			fmt.eprintfln("STUCK for %v on %s:\n%.3000s\n--- where: %v\n%.4000s%.300s", STUCK_AFTER, path, string(data), err, string(stack), string(said))
		}
	}
}

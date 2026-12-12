package skald

import "base:intrinsics"
import "base:runtime"

// The core's one sort: stable (equal elements keep their order), O(n log n)
// comparisons and moves at worst. Runs of SORT_RUN elements are insertion
// sorted, then merged in pairs through a buffer on the temp allocator (inputs
// up to SORT_RUN need none). `sort_by` and `sort_by_ctx` (a `less` that reads
// a value it is given, never `context.user_ptr`, which belongs to the app)
// are the typed faces; the work is done once, on bytes, by `sort_bytes`, so
// an element type costs a small wrapper rather than a sort of its own.
// `less` must be a strict weak order.
@(private)
SORT_RUN :: 16

@(private)
Sort_Less :: #type proc(less: rawptr, a, b: rawptr) -> bool

@(private)
sort_by :: proc(data: []$E, less: proc(a, b: E) -> bool) {
	if len(data) < 2 || size_of(E) == 0 do return
	sort_bytes(raw_data(data), len(data), size_of(E), align_of(E), rawptr(less), proc(less: rawptr, a, b: rawptr) -> bool {
		return (proc(a, b: E) -> bool)(less)((^E)(a)^, (^E)(b)^)
	})
}

@(private)
sort_by_ctx :: proc(data: []$E, ctx: $C, less: proc(ctx: C, a, b: E) -> bool) {
	if len(data) < 2 || size_of(E) == 0 do return
	Closure :: struct {
		less: proc(ctx: C, a, b: E) -> bool,
		ctx:  C,
	}
	cl := Closure{less, ctx}
	sort_bytes(raw_data(data), len(data), size_of(E), align_of(E), &cl, proc(cl: rawptr, a, b: rawptr) -> bool {
		c := (^Closure)(cl)
		return c.less(c.ctx, (^E)(a)^, (^E)(b)^)
	})
}

// The scratch element of an insertion sort, aligned for any element type up
// to SORT_SCRATCH_ALIGN (`call` reads elements through typed pointers).
@(private)
SORT_SCRATCH_ALIGN :: 16

@(private)
Sort_Scratch :: struct #align(SORT_SCRATCH_ALIGN) {
	bytes: [64]byte,
}

// `size` and `align` are the element type's: every buffer the sort makes
// holds elements, so it is aligned for them.
@(private)
sort_scratch :: proc(size, align: int) -> rawptr {
	p, _ := runtime.mem_alloc(size, align, context.temp_allocator)
	return raw_data(p)
}

// Never inlined, and sized rather than specialized per caller: one copy
// serves every caller.
@(private, optimization_mode = "favor_size")
sort_bytes :: #force_no_inline proc(data: rawptr, n, size, align: int, less: rawptr, call: Sort_Less) {
	if size == 0 do return // equal elements, nothing to move
	base := ([^]byte)(data)
	at :: #force_inline proc "contextless" (p: [^]byte, i, size: int) -> rawptr {return &p[i * size]}

	// Insertion sort of each run: the element moves left past the greater
	// ones before it, held in `tmp` meanwhile.
	small: Sort_Scratch
	tmp := rawptr(&small) if size <= len(small.bytes) && align <= SORT_SCRATCH_ALIGN else sort_scratch(size, align)
	for lo := 0; lo < n; lo += SORT_RUN {
		hi := min(lo + SORT_RUN, n)
		for i in lo + 1 ..< hi {
			if !call(less, at(base, i, size), at(base, i - 1, size)) do continue
			intrinsics.mem_copy_non_overlapping(tmp, at(base, i, size), size)
			j := i - 1
			for j > lo && call(less, tmp, at(base, j - 1, size)) do j -= 1
			intrinsics.mem_copy(at(base, j + 1, size), at(base, j, size), (i - j) * size)
			intrinsics.mem_copy_non_overlapping(at(base, j, size), tmp, size)
		}
	}
	if n <= SORT_RUN do return

	// Merge runs of `width` in pairs from `src` into `dst`, doubling `width`
	// each pass. On a tie the left run's element goes first.
	src, dst := base, ([^]byte)(sort_scratch(n * size, align))
	for width := SORT_RUN; width < n; width *= 2 {
		for lo := 0; lo < n; lo += 2 * width {
			mid, hi := min(lo + width, n), min(lo + 2 * width, n)
			if mid == hi || !call(less, at(src, mid, size), at(src, mid - 1, size)) {
				intrinsics.mem_copy_non_overlapping(at(dst, lo, size), at(src, lo, size), (hi - lo) * size)
				continue
			}
			i, j, k := lo, mid, lo
			for i < mid && j < hi {
				if call(less, at(src, j, size), at(src, i, size)) {
					intrinsics.mem_copy_non_overlapping(at(dst, k, size), at(src, j, size), size)
					j += 1
				} else {
					intrinsics.mem_copy_non_overlapping(at(dst, k, size), at(src, i, size), size)
					i += 1
				}
				k += 1
			}
			intrinsics.mem_copy_non_overlapping(at(dst, k, size), at(src, i, size), (mid - i) * size)
			k += mid - i
			intrinsics.mem_copy_non_overlapping(at(dst, k, size), at(src, j, size), (hi - j) * size)
		}
		src, dst = dst, src
	}
	if src != base do intrinsics.mem_copy_non_overlapping(base, src, n * size)
}

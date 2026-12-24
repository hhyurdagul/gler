package skald_tests

import "core:fmt"
import "core:mem"
import "core:testing"
import sk "../skald"

@(private = "file")
style_of :: proc(ui: ^sk.UI, id: string) -> sk.Style {return sk.computed_style(ui, sk.find(ui, id))}

// The cascade key once held a sheet's index in 8 bits: the 257th sheet
// lost to the first ones.
@(test)
review_later_sheets_win_past_256 :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "a"))
	for k in 0 ..< 300 do sk.add_stylesheet(ui, fmt.tprintf("s%d", k), fmt.tprintf("#a {{ width: %dpx }}", k))
	sk.update(ui)
	testing.expect_value(t, style_of(ui, "a").width, sk.Length{299, .Px})
}

// What the UI keeps lives on its own allocator, whatever allocator the
// caller's context has when it adds a sheet or updates.
@(test)
review_nothing_kept_on_the_callers_allocator :: proc(t: ^testing.T) {
	ui := new_ui()
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	left :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator, what: string) {
		for _, e in track.allocation_map do testing.expectf(t, false, "%s: %d bytes left on the caller's allocator, from %v", what, e.size, e.location)
		clear(&track.allocation_map)
	}
	{
		context.allocator = mem.tracking_allocator(&track)
		root := sk.mount(ui, sk.col(id = "root"))
		sk.add(ui, root, sk.text("x", id = "x"))
		left(t, &track, "build")
		for k in 0 ..< 4 {
			css := fmt.tprintf(`
@keyframes k%d {{ from {{ width: 1px }} to {{ width: %dpx }} }}
@layer a.b, c;
@media (min-width: %dpx) {{ #x {{ color: red }} }}
@container box (width > %dpx) {{ #x {{ color: blue }} }}
#root {{ container: box%d / inline-size; counter-reset: n%d; --a: %dpx }}
#root::before {{ content: "a%d" counter(n%d); quotes: "%d" "x" }}
#x {{ width: calc(100%% - var(--a)); transition: all %dms; animation: k%d %dms; background: linear-gradient(red %dpx, blue);
 clip-path: circle(%dpx); grid-template-columns: [q%d] %dpx; cursor: url(a%d), auto; font-feature-settings: "ss0%d"; font-variation-settings: "wght" %d;
 grid-column-start: q%d; box-shadow: %dpx 0 red; transform: rotate(%ddeg); filter: blur(%dpx); border-radius: %dpx; border-image-width: %dpx; object-position: %dpx 0; text-decoration: underline }}
`, k, k, k, k, k, k, k, k, k, k, k + 100, k, k + 200, k, k, k, k, k, k, k + 1, k, k, k, k, k, k, k)
			for e in sk.add_stylesheet(ui, "a.css", css) do testing.expectf(t, false, "%v", e)
			left(t, &track, "add_stylesheet")
			sk.update(ui)
			left(t, &track, "update")
			sk.step_clock(ui, 50)
			sk.update(ui)
			left(t, &track, "tick")
			sk.set_var(ui, sk.find(ui, "x"), "--a", fmt.tprintf("%dpx", k + 7))
			sk.set_class(ui, sk.find(ui, "x"), "z", k % 2 == 0)
			sk.update(ui)
			left(t, &track, "set_var")
		}
		sk.remove_stylesheet(ui, "a.css")
		sk.update(ui)
		left(t, &track, "remove_stylesheet")
	}
	sk.destroy(ui)
}

// A path's line at 0 became a curve when the other path had one there:
// unlike paths change at once.
@(test)
review_unlike_paths_do_not_interpolate :: proc(t: ^testing.T) {
	ui := new_ui(`#a { width: 100px; height: 100px; clip-path: path("M0 0 L100 0 L100 100 Z"); transition: all 1000ms linear }
#a.b { clip-path: path("M0 0 C10 10 20 20 100 0 L100 100 Z") }`)
	defer sk.destroy(ui)
	a := sk.mount(ui, sk.col(id = "a"))
	sk.update(ui)
	sk.set_class(ui, a, "b", true)
	sk.update(ui)
	testing.expect_value(t, sk.transitions_running(ui, a), 0)
}

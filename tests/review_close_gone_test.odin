#+build !js
package gler_tests

import "core:testing"
import "core:thread"
import "core:time"
import "../gler"

@(private = "file")
Msg :: enum {
	Go,
}

// The compositor is gone and the app refused to close: it ends all the same.
// SDL's wait never came back, at 100% of a CPU (here, without a compositor to
// kill, it sleeps until the post).
@(test)
review_close_ends_without_a_compositor :: proc(t: ^testing.T) {
	ui := review_render_try_window(t)
	if ui == nil do return
	defer review_render_done(ui)
	for _ in 0 ..< 12 {
		gler.post(ui, Msg.Go)
		gler.wait(ui)
	}
	ui.window.os.gone = true
	late := thread.create_and_start_with_poly_data(ui, proc(ui: ^gler.UI) {
		time.sleep(500 * time.Millisecond)
		gler.post(ui, Msg.Go)
	})
	from := time.tick_now()
	testing.expect(t, !gler.wait(ui))
	testing.expect(t, time.tick_since(from) < 400 * time.Millisecond, "it waited for an event")
	thread.destroy(late)
}

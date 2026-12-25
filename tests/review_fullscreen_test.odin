#+build !js
package gler_tests

import "core:testing"
import SDL "vendor:sdl3"
import "../gler"

@(private = "file")
Msg :: enum {
	Go,
}

// On, off and off again before the system answers. On Wayland SDL drops what
// comes after the first, whose answer is this one: the window has to ask again.
@(test)
review_fullscreen_off_twice_before_the_system_answers :: proc(t: ^testing.T) {
	ui := review_render_try_window(t)
	if ui == nil do return
	defer review_render_done(ui)
	turns :: proc(ui: ^gler.UI) {
		for _ in 0 ..< 12 {
			gler.post(ui, Msg.Go)
			gler.wait(ui)
		}
	}
	turns(ui)
	gler.set_window_fullscreen(ui, true)
	gler.set_window_fullscreen(ui, false)
	gler.set_window_fullscreen(ui, false)
	_ = SDL.SetWindowFullscreen(ui.window.os.handle, true)
	turns(ui)
	testing.expect(t, !gler.is_window_fullscreen(ui), "the last call was forgotten")
}

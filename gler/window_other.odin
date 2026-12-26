#+build !linux:default
#+build !js
package gler

import raster "raster"

// What only Linux's Wayland session needs (window_linux.odin,
// window_shm_linux.odin, window_sight_linux.odin).

@(private)
Decor_Setup :: struct {}

@(private)
window_decor_begin :: proc(borderless: bool) -> Decor_Setup {
	return {}
}

@(private)
window_decor_end :: proc(d: Decor_Setup) {}

@(private)
window_server_gone :: proc(ui: ^UI) -> bool {
	return false
}

@(private)
Shm_Window :: struct {}

@(private)
shm_blit :: proc(ui: ^UI, c: ^raster.Canvas, parts: [][4]int) -> (shown, handled: bool) {
	return
}

@(private)
shm_close :: proc(ui: ^UI) {}

@(private)
Frame_Watch :: struct {}

@(private)
frame_watch :: proc(ui: ^UI) {}

@(private)
frame_watch_late :: proc(ui: ^UI) -> bool {
	return false
}

@(private)
frame_watch_anew :: proc(ui: ^UI) {}

@(private)
frame_watch_close :: proc(ui: ^UI) {}

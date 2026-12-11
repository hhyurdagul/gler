#+build !linux
package skald

// Only Linux's Wayland session needs anything set up around SDL's start
// (window_linux.odin).

@(private)
Decor_Setup :: struct {}

@(private)
window_decor_begin :: proc(borderless: bool) -> Decor_Setup {
	return {}
}

@(private)
window_decor_end :: proc(d: Decor_Setup) {}

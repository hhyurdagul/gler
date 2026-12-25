#+build !linux:default
#+build !windows
#+build !darwin:default
#+build !js
package skald

// No accessibility backend on this platform yet (a11y.odin).

@(private)
A11y_Backend :: struct {}

@(private)
a11y_backend_sync :: proc(ui: ^UI) {}

@(private)
a11y_backend_poll :: proc(ui: ^UI) -> bool {
	return false
}

@(private)
a11y_backend_destroy :: proc(ui: ^UI) {}

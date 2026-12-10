#+build linux
package skald

// The accessibility backend of this platform (a11y.odin): stub.

@(private)
A11y_Backend :: struct {}

// Brings assistive technology up to date after an update.
@(private)
a11y_backend_sync :: proc(ui: ^UI) {}

// Answers its requests; true when that made events for the app.
@(private)
a11y_backend_poll :: proc(ui: ^UI) -> bool {
	return false
}

@(private)
a11y_backend_destroy :: proc(ui: ^UI) {}

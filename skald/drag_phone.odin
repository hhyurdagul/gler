#+build darwin:iphone, darwin:iphonesimulator, linux:android
package skald

// Nothing can be dragged from a phone's app into another yet.

@(private)
Drag_Window :: struct {}

@(private)
window_drag_start :: proc(ui: ^UI, out: ^Drag_Out) -> string {
	return "nothing can be dragged out of the app on a phone"
}

@(private)
window_drag_poll :: proc(ui: ^UI) {}

@(private)
window_drag_watch :: proc(ui: ^UI) {}

@(private)
window_drag_close :: proc(ui: ^UI) {}

#+build js
package skald

// No descriptors to watch in a browser (fd_watch.odin).
@(private)
Fd_Watcher :: struct {}

@(private)
watcher_sync :: proc(ui: ^UI) {}

@(private)
watcher_woken :: proc(ui: ^UI) {}

@(private)
watcher_answer :: proc(ui: ^UI) {}

@(private)
watcher_stop :: proc(ui: ^UI) {}

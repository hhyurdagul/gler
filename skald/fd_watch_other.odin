#+build !linux
#+build !darwin
#+build !freebsd
#+build !openbsd
#+build !netbsd
package skald

// No descriptors to watch on these platforms yet: no control socket, no
// accessibility bus (fd_watch_posix.odin).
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

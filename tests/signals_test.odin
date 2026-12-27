#+build linux, darwin
package gler_tests

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "../gler"

// Signals (gler/socket_posix.odin, end_on_signals): this program starts itself
// again as an app without a window (GLER_SIGNAL_TEST_APP), which says on stdout
// that it runs and, as it ends, that it saved.

@(init, private = "file")
start :: proc "contextless" () {
	context = runtime.default_context()
	if os.get_env("GLER_SIGNAL_TEST_APP", context.temp_allocator) == "" do return
	Ev :: enum {Ready}
	ui := gler.create({no_system_fonts = true})
	gler.mount(ui, gler.text("a"))
	gler.post(ui, Ev.Ready)
	gler.loop(ui, 0, proc(ui: ^gler.UI, app: ^int, events: []gler.Event) {
		for ev in events do if _, ok := gler.action(ev, Ev); ok do fmt.println("runs")
	}, proc(ui: ^gler.UI, app: ^int) {
		fmt.println("saved")
	})
	os.exit(0)
}

// Ctrl+C and a plain `kill` end an app started with --headless as `quit` does.
@(test)
signals_end_a_headless_app_after_on_quit :: proc(t: ^testing.T) {
	exe, _ := os.get_executable_path(context.temp_allocator)
	env, _ := os.environ(context.temp_allocator)
	whole := make([]string, len(env) + 1, context.temp_allocator)
	copy(whole, env)
	whole[len(env)] = "GLER_SIGNAL_TEST_APP=1"
	for sig in ([]posix.Signal{.SIGINT, .SIGTERM}) {
		socket := fmt.tprintf("/tmp/gler-signal-test-%d-%v.sock", posix.getpid(), sig)
		r, w, _ := os.pipe()
		defer _ = os.close(r)
		app, err := os.process_start({command = {exe, "--headless", "--control", socket}, env = whole, stdout = w})
		_ = os.close(w)
		if !testing.expectf(t, err == nil, "%v", err) do return
		said: strings.Builder
		strings.builder_init(&said, context.temp_allocator)
		sent := false
		for {
			buf: [64]u8
			n, rerr := os.read(r, buf[:])
			if n > 0 do strings.write_bytes(&said, buf[:n])
			if n <= 0 || rerr != nil do break
			if !sent && strings.contains(strings.to_string(said), "runs") {
				posix.kill(posix.pid_t(app.pid), sig)
				sent = true
			}
		}
		state, _ := os.process_wait(app)
		testing.expectf(t, state.exit_code == 0 && strings.contains(strings.to_string(said), "saved"), "%v: exit %d, %q", sig, state.exit_code, strings.to_string(said))
		testing.expectf(t, !os.exists(socket), "%v: its socket went", sig)
	}
}

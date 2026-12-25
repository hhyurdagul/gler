package gler_tests

import "base:runtime"
import "core:os"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "../gler"

@(private = "file")
Post :: enum {Load, Loaded, Quit, Step}

POSTERS :: 4
POSTS_EACH :: 2000

@(private = "file")
Poster :: struct {
	ui: ^gler.UI,
	k:  int,
}

@(private = "file")
run_poster :: proc(p: ^Poster) {
	for n in 0 ..< POSTS_EACH do gler.post(p.ui, Post.Step, p.k * POSTS_EACH + n)
}

// Posts of several threads at once all arrive, each thread's in order, as
// Action events without a node or a timer.
@(test)
post_from_threads_arrives_in_order :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col())
	posters: [POSTERS]Poster
	threads: [POSTERS]^thread.Thread
	for k in 0 ..< POSTERS {
		posters[k] = {ui, k}
		threads[k] = thread.create_and_start_with_poly_data(&posters[k], run_poster)
	}
	next: [POSTERS]int
	total := 0
	start := time.tick_now()
	for total < POSTERS * POSTS_EACH && time.tick_since(start) < 20 * time.Second {
		gler.update(ui)
		for ev in gler.poll(ui) {
			msg, ok := gler.action(ev, Post)
			testing.expect(t, ok && msg == .Step && ev.node == {} && ev.timer == 0)
			k, n := ev.action.data / POSTS_EACH, ev.action.data % POSTS_EACH
			testing.expect_value(t, n, next[k])
			next[k] = n + 1
			total += 1
		}
		clear(&ui.events)
	}
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	testing.expect_value(t, total, POSTERS * POSTS_EACH)
}

// An app that loads something on a thread: #load starts it, the thread
// reports back 30 ms later.
@(private = "file")
Loader :: struct {
	ui:     ^gler.UI,
	worker: ^thread.Thread,
	waits:  int, // turns of the app's loop
}

@(private = "file")
loader_ui :: proc(config: gler.Config) -> ^gler.UI {
	cfg := config
	cfg.quiet, cfg.ignore_args, cfg.no_window, cfg.no_system_fonts = true, true, true, true
	cfg.size = {200, 100}
	ui := gler.create(cfg)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("idle", id = "status"),
		gler.button("Load", Post.Load, id = "load"),
		gler.button("Quit", Post.Quit, id = "leave"),
	}))
	return ui
}

@(private = "file")
loader_loop :: proc(ui: ^gler.UI) -> Loader {
	l := Loader{ui = ui}
	status := gler.find(ui, "status")
	for gler.wait(ui) {
		l.waits += 1
		for ev in gler.poll(ui) {
			msg := gler.action(ev, Post) or_continue
			switch msg {
			case .Load:
				if l.worker != nil do continue
				gler.set_text(ui, status, "loading")
				l.worker = thread.create_and_start_with_poly_data(ui, proc(ui: ^gler.UI) {
					time.sleep(30 * time.Millisecond)
					gler.post(ui, Post.Loaded, 7)
				})
			case .Loaded:
				gler.set_text(ui, status, fmt.tprintf("loaded %d", ev.action.data))
				gler.add(ui, gler.find(ui, "root"), gler.text("row", class = "row"))
			case .Quit:
				gler.quit(ui)
			case .Step:
			}
		}
		free_all(context.temp_allocator)
	}
	if l.worker != nil {
		thread.join(l.worker)
		thread.destroy(l.worker)
	}
	return l
}

// `wait` in a commands file: "" is success, else what the failure says.
@(test)
wait_command_in_a_file :: proc(t: ^testing.T) {
	Case :: struct {
		commands, failure: string,
	}
	cases := []Case {
		// What a thread posts, by text, by count, by absence, by key.
		{"click #load\nexpect #status loading\nwait #status \"loaded 7\"\nexpect #status \"loaded 7\"\n", ""},
		{"click #load\nwait --count 1 .row\n", ""},
		{"click #load\nwait --not #status loading\nexpect #status \"loaded 7\"\n", ""},
		{"click #load\nwait \"#root/text[1]\" row\n", ""},
		{"wait #status idle\nwait --not .row\nwait --not \"#root/text[1]\"\n", ""}, // holds already
		// Time runs out: what was there instead.
		{"wait --timeout 0.05 #status loaded\n", `wait.txt:1: wait --timeout 0.05 #status loaded: #status shows "idle", expected "loaded" (waited 0.05 s)`},
		{"wait --timeout 0.05 .row\n", `wait.txt:1: wait --timeout 0.05 .row: no node matches '.row' (waited 0.05 s)`},
		{"wait --timeout 0.05 \"#root/row[0]\"\n", `wait.txt:1: wait --timeout 0.05 "#root/row[0]": no node matches '#root/row[0]' (waited 0.05 s)`},
		// What can never hold fails at once, not after the 5 s.
		{"wait \"#root/what\"\n", `wait.txt:1: wait "#root/what": bad key '#root/what': 'what' is not kind[n]`},
		{"wait --timeout 0 #status\n", `wait.txt:1: wait --timeout 0 #status: --timeout takes seconds, above 0 and at most 3600; usage: wait [--timeout SECONDS] [--not] [--count N] [--state STATE] SEL [TEXT]`},
		{"wait --timeout\n", `wait.txt:1: wait --timeout: --timeout takes seconds, above 0 and at most 3600; usage: wait [--timeout SECONDS] [--not] [--count N] [--state STATE] SEL [TEXT]`},
		{"wait\n", `wait.txt:1: wait: usage: wait [--timeout SECONDS] [--not] [--count N] [--state STATE] SEL [TEXT]`},
		{"expect --timeout 1 #status\n", `wait.txt:1: expect --timeout 1 #status: unknown flag '--timeout'; usage: expect [--not] [--count N] [--state STATE] SEL [TEXT]`},
	}
	for c in cases {
		ui := loader_ui({commands = c.commands, commands_name = "wait.txt"})
		start := time.tick_now()
		loader_loop(ui)
		testing.expect_value(t, gler.run_failure(ui), c.failure)
		testing.expectf(t, time.tick_since(start) < 4 * time.Second, "%q waited past its condition", c.commands)
		gler.destroy(ui)
	}
}

// A timer does not fire on a paused clock: the failure says how to go on.
@(test)
wait_command_names_the_paused_clock :: proc(t: ^testing.T) {
	ui := loader_ui({commands = "wait --timeout 0.02 #status loaded\n", commands_name = "wait.txt"})
	defer gler.destroy(ui)
	gler.after(ui, 1000, Post.Loaded)
	loader_loop(ui)
	testing.expectf(t, strings.contains(gler.run_failure(ui), "`clock step MS` fires timers"), "%s", gler.run_failure(ui))
}

@(private = "file")
Wait_Clients :: struct {
	path:            string,
	waited, clicked: string, // the replies, on the heap
	took:            time.Duration,
	began:           sync.Sema,
	last:            string, // the second client's command
}

@(private = "file")
run_wait_client :: proc(c: ^Wait_Clients) {
	conn, err := gler.connect_control(c.path, 5000)
	sync.sema_post(&c.began)
	if err != "" do return
	defer gler.disconnect(&conn)
	start := time.tick_now()
	reply, _ := gler.round_trip(&conn, `wait --timeout 15 #status "loaded 7"`, 20_000)
	c.took = time.tick_since(start)
	c.waited = strings.clone(reply, runtime.heap_allocator())
}

@(private = "file")
run_other_client :: proc(c: ^Wait_Clients) {
	sync.sema_wait(&c.began)
	time.sleep(50 * time.Millisecond) // the other client's `wait` has begun
	conn, err := gler.connect_control(c.path, 5000)
	if err != "" do return
	defer gler.disconnect(&conn)
	reply, _ := gler.round_trip(&conn, c.last, 5000)
	c.clicked = strings.clone(reply, runtime.heap_allocator())
	if c.last != "click #load" do return
	// Quit once the first client has its answer.
	for _ in 0 ..< 300 {
		seen, _ := gler.round_trip(&conn, `expect #status "loaded 7"`, 5000)
		if strings.has_prefix(seen, `{"ok":true`) do break
		time.sleep(10 * time.Millisecond)
	}
	gler.round_trip(&conn, "quit", 5000)
}

@(private = "file")
wait_over_socket :: proc(t: ^testing.T, name, last: string) -> (c: Wait_Clients, l: Loader) {
	c.path = strings.clone(tmp_path("gler-%s-test-%d.sock", name, os.get_pid()))
	defer delete(c.path)
	c.last = last
	ui := loader_ui({control = c.path})
	a := thread.create_and_start_with_poly_data(&c, run_wait_client)
	b := thread.create_and_start_with_poly_data(&c, run_other_client)
	l = loader_loop(ui)
	gler.destroy(ui) // closes the connections: nobody waits for an answer that never comes
	for th in ([]^thread.Thread{a, b}) {
		thread.join(th)
		thread.destroy(th)
	}
	return
}

// One client's `wait` does not hold up another, whose click starts the work;
// the thread's post wakes the sleeping app, and the reply tells what changed.
@(test)
wait_command_lets_other_clients_act :: proc(t: ^testing.T) {
	c, l := wait_over_socket(t, "wait", "click #load")
	defer delete(c.waited, runtime.heap_allocator())
	defer delete(c.clicked, runtime.heap_allocator())
	testing.expectf(t, strings.contains(c.clicked, `"result":"clicked"`), "%s", c.clicked)
	testing.expectf(t, strings.has_prefix(c.waited, `{"ok":true`) && strings.contains(c.waited, `"result":"met"`) && strings.contains(c.waited, `#status text \"idle\" → \"loaded 7\"`), "%s", c.waited)
	testing.expectf(t, c.took < 5 * time.Second, "the post did not wake the app: answered after %v", c.took)
	testing.expectf(t, l.waits <= 4, "%d turns for a click and a post", l.waits)
}

// The app quits while a client waits: the client is told.
@(test)
wait_command_is_answered_when_the_app_quits :: proc(t: ^testing.T) {
	for last in ([]string{"quit", "click #leave"}) {
		c, _ := wait_over_socket(t, "wait-quit", last)
		testing.expectf(t, strings.has_prefix(c.waited, `{"ok":false,"error":"#status shows \"idle\", expected \"loaded 7\" (the app quit)"`), "%s: %s", last, c.waited)
		delete(c.waited, runtime.heap_allocator())
		delete(c.clicked, runtime.heap_allocator())
	}
}

// `ctl` gives a `wait` its own time on top of what any command gets.
@(test)
wait_command_extends_ctl_timeout :: proc(t: ^testing.T) {
	testing.expect_value(t, gler.reply_timeout_ms(`wait --timeout 60 --not "#a b"`, 30_000), 90_000)
	testing.expect_value(t, gler.reply_timeout_ms(`wait #a`, 30_000), 35_000)
	testing.expect_value(t, gler.reply_timeout_ms(`wait --timeout x #a`, 30_000), 30_000)
	testing.expect_value(t, gler.reply_timeout_ms(`click #a`, 30_000), 30_000)
}

package gler_tests

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import "core:unicode/utf8"
import "../gler"

@(private = "file")
Rs_Msg :: enum {Go, Tick, Part, Other}

@(private = "file")
rs_ui :: proc(commands := "", control := "") -> ^gler.UI {
	return gler.create({size = {300, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = commands, commands_name = "rs.txt", control = control})
}

// --- Widgets ---

@(private = "file")
Mounts :: struct {
	name:  string,
	log:   ^strings.Builder,
	other: ^gler.Node, // removed by its on_mount
	adds:  bool,     // its on_mount adds a widget "late" and logs when it is done
}

@(private = "file")
mounts :: proc(m: Mounts, ref: ^gler.Node = nil, children: []gler.Desc = nil) -> gler.Desc {
	s := new_clone(m, context.temp_allocator)
	d := gler.widget(gler.col(children = children), s, proc(ui: ^gler.UI, node: gler.Node, m: ^Mounts, ev: gler.Event) -> bool {
		return false
	}, on_mount = proc(ui: ^gler.UI, node: gler.Node, m: ^Mounts) {
		fmt.sbprintf(m.log, "%s ", m.name)
		if m.other != nil do gler.remove(ui, m.other^)
		if m.adds {
			gler.add(ui, node, mounts({name = "late", log = m.log}))
			fmt.sbprintf(m.log, "/%s ", m.name)
		}
	})
	d.ref = ref
	return d
}

// A widget's on_mount removes another widget of the same mount, whose own
// on_mount is still to come: that one is not called (it was called with no
// widget at its node, a crash).
@(test)
review_system_on_mount_removes_a_widget_not_told_yet :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	log := strings.builder_make(context.temp_allocator)
	second: gler.Node
	gler.mount(ui, gler.col(children = {
		mounts({name = "a", log = &log, other = &second}),
		mounts({name = "b", log = &log}, &second),
		mounts({name = "c", log = &log}),
	}))
	testing.expect_value(t, strings.to_string(log), "a c ")
	testing.expect(t, !gler.is_valid(ui, second))
}

// A mount inside an on_mount tells its own widgets, not the ones of the
// mount around it: a widget still comes after all of its parts.
@(test)
review_system_nested_mounts_tell_parts_first :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	log := strings.builder_make(context.temp_allocator)
	gler.mount(ui, mounts({name = "outer", log = &log}, children = {mounts({name = "inner", log = &log, adds = true})}))
	testing.expect_value(t, strings.to_string(log), "inner late /inner outer ")
}

// A widget slower than its own timer whose handler brings the UI up to date
// (`focus`, a scroll: `update` fires the timer again) gets the next firing
// in the next turn: commands run, and the loop ends.
@(test)
review_system_widget_that_updates_does_not_starve_the_loop :: proc(t: ^testing.T) {
	Slow :: struct {calls: ^int}
	ui := rs_ui("clock run\nexpect #b\nquit\n")
	defer gler.destroy(ui)
	calls := 0
	s := new_clone(Slow{&calls}, context.temp_allocator)
	node := gler.mount(ui, gler.widget(gler.col(children = {gler.button("b", Rs_Msg.Go, id = "b")}), s, proc(ui: ^gler.UI, node: gler.Node, s: ^Slow, ev: gler.Event) -> bool {
		if _, ok := gler.action(ev, Rs_Msg); !ok do return false
		s.calls^ += 1
		if s.calls^ > 200 { // it never ends
			gler.quit(ui)
			for tm in ui.timers do gler.stop_timer(ui, tm.id)
			return true
		}
		time.sleep(2 * time.Millisecond)
		gler.update(ui)
		return true
	}))
	gler.run_clock(ui)
	gler.every(ui, 1, Rs_Msg.Tick, owner = node)
	time.sleep(2 * time.Millisecond)
	for gler.wait(ui) do free_all(context.temp_allocator)
	testing.expect_value(t, gler.run_failure(ui), "")
	testing.expectf(t, calls < 50, "%d timer events before three commands ran", calls)
}

// The same when each firing makes other events too: here the focus moves
// (Blur, Focus), as a tick that scrolls a list has rows to fill.
@(test)
review_system_slow_timer_with_other_events_does_not_starve_the_loop :: proc(t: ^testing.T) {
	ui := rs_ui("clock run\nexpect #b\nexpect #a\nquit\n")
	defer gler.destroy(ui)
	a, b: gler.Node
	gler.mount(ui, gler.col(children = {gler.button("a", Rs_Msg.Go, id = "a", ref = &a), gler.button("b", Rs_Msg.Go, id = "b", ref = &b)}))
	gler.run_clock(ui)
	gler.every(ui, 1, Rs_Msg.Tick)
	time.sleep(2 * time.Millisecond)
	waits := 0
	start := time.tick_now()
	for gler.wait(ui) {
		waits += 1
		if time.tick_since(start) > 5 * time.Second do break
		for ev in gler.poll(ui) do if msg, ok := gler.action(ev, Rs_Msg); ok && msg == .Tick {
			time.sleep(3 * time.Millisecond)
			gler.focus(ui, b if waits % 2 == 0 else a)
		}
		free_all(context.temp_allocator)
	}
	testing.expectf(t, time.tick_since(start) < 5 * time.Second, "%d waits and the commands did not end", waits)
	testing.expect_value(t, gler.run_failure(ui), "")
}

// A widget removes a part and does not consume the part's event: nobody
// after it gets an event about a node that is gone.
@(test)
review_system_widget_event_of_a_removed_part_goes_with_it :: proc(t: ^testing.T) {
	Part :: struct {part: gler.Node}
	ui := new_ui()
	defer gler.destroy(ui)
	s := new_clone(Part{}, context.temp_allocator)
	gler.mount(ui, gler.widget(gler.col(children = {gler.button("x", Rs_Msg.Part, id = "x", ref = &s.part)}), s, proc(ui: ^gler.UI, node: gler.Node, s: ^Part, ev: gler.Event) -> bool {
		if ev.kind == .Action do gler.remove(ui, s.part)
		return false
	}))
	gler.click(ui, gler.find(ui, "x"))
	stale := 0
	for gler.wait(ui) do for ev in gler.poll(ui) do if ev.kind != .Key && !gler.is_valid(ui, ev.node) do stale += 1
	testing.expect_value(t, stale, 0)
}

// --- Trees ---

// Removing the node whose tooltip shows takes the tooltip away: the
// siblings after the tooltip still go.
@(test)
review_system_clear_children_with_a_tooltip_shown :: proc(t: ^testing.T) {
	ui := new_ui("button { width: 80px; height: 30px }")
	defer gler.destroy(ui)
	a := gler.mount(ui, gler.button("a", Rs_Msg.Go, tooltip = "Tip"))
	gler.update(ui)
	r := gler.rect(ui, a)
	gler.pointer_move(ui, {r.x + 5, r.y + 5})
	gler.step_clock(ui, 600)
	gler.update(ui)
	testing.expect_value(t, gler.child_count(ui, gler.root(ui)), 2)
	gler.mount(ui, gler.text("after"))
	gler.mount(ui, gler.text("last"))
	gler.clear_children(ui, gler.root(ui))
	testing.expect_value(t, gler.child_count(ui, gler.root(ui)), 0)
}

// The app takes a span out of the paragraph being edited, or hides one: the
// caret and the selection stay in the text there is.
@(test)
review_system_caret_stays_in_a_paragraph_that_loses_spans :: proc(t: ^testing.T) {
	for how in 0 ..< 4 {
		for key in ([]gler.Key{.None, .Backspace, .Left, .Delete, .Up, .Home}) {
			ui := new_ui(".gone { display: none }")
			defer gler.destroy(ui)
			first, last: gler.Node
			p := gler.mount(ui, gler.para(editable = true, children = {gler.span("één ", ref = &first), gler.span("two three", ref = &last)}))
			gler.focus(ui, p)
			gler.set_selection(ui, p, 2, 15)
			switch how {
			case 0: gler.remove(ui, last)
			case 1: gler.set_class(ui, last, "gone", true)
			case 2: gler.move_node(ui, last, gler.mount(ui, gler.para()))
			case 3: gler.set_text(ui, first, "日本") // 2 is inside its first character
			}
			if key != .None do gler.key_down(ui, key)
			else do gler.update(ui)
			text := gler.rich_text(ui, p)
			anchor, caret := gler.selection(ui, p)
			testing.expectf(t, caret <= len(text) && anchor <= len(text), "%d %v: %d-%d of %q", how, key, anchor, caret, text)
			_ = gler.snapshot_text(ui, context.temp_allocator)
			_ = gler.a11y_tree(ui)
			gler.text_input(ui, "x")
			testing.expectf(t, utf8.valid_string(gler.rich_text(ui, p)), "%d %v: %q", how, key, gler.rich_text(ui, p))
		}
	}
}

// What the UI keeps lives on its own allocator, whatever `context.allocator`
// a handler set (an arena it frees after the batch): here one that refuses.
@(test)
review_system_ui_keeps_nothing_on_the_callers_allocator :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	context.allocator = mem.panic_allocator()
	n := gler.mount(ui, gler.col(class = "g", children = {gler.text("a"), gler.text("b")}))
	for k in 0 ..< 3 {
		errs := gler.add_stylesheet(ui, "a.css", fmt.tprintf(`
.g {{ container: c%d / inline-size; counter-reset: x %d; quotes: "%d" "b"; display: grid; grid-template-columns: [n%d] 1fr [m%d] 2fr; transition: width 1%dms }}
.g::before {{ content: "x%d" counter(x) open-quote }}
@container c%d (min-width: 10px) {{ text {{ color: red }} }}
`, k, k, k, k, k, k, k, k))
		testing.expect_value(t, len(errs), 0)
		gler.update(ui)
	}
	// Enough lists that nothing names any more to have them swept.
	for k in 0 ..< 600 {
		errs := gler.add_stylesheet(ui, "a.css", fmt.tprintf(".g {{ container-name: c%d; content: \"%d\"; counter-reset: x%d; quotes: \"%d\" \"b\"; grid-template-columns: [n%d] 1fr; transition: width %dms; background-position: %dpx, 1px }}", k, k, k, k, k, k, k))
		testing.expect_value(t, len(errs), 0)
		gler.update(ui)
		free_all(context.temp_allocator)
	}
	testing.expect(t, gler.is_valid(ui, n))
}

// A resizer dragged as far as a pointer can be gives a size layout holds, not
// one whose sums are infinite and then NaN for every box after it.
@(test)
review_system_resizing_past_any_length :: proc(t: ^testing.T) {
	ui := rs_ui("drag 95 35 3e38 3e38\ndrag 95 35 --by -3e38 3e38\n")
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "a.css", ".r { width: 100px; height: 40px; resize: both; overflow: auto } * { flex-shrink: 0 }")
	nodes: [12]gler.Node
	for &n in nodes do n = gler.mount(ui, gler.col(class = "r", children = {gler.text("x")}))
	for gler.wait(ui) do free_all(context.temp_allocator)
	testing.expect_value(t, gler.run_failure(ui), "")
	r := gler.rect(ui, nodes[0])
	testing.expectf(t, r.w > 100 && r.w < 1e8 && r.h > 40 && r.h < 1e8, "%v", r)
	testing.expectf(t, gler.rect(ui, nodes[11]).y < 1e9, "%v", gler.rect(ui, nodes[11]))
}

// --- Timers ---

// A timer whose owner went is let go at once, not when it would have fired.
@(test)
review_system_timers_go_with_their_owner :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	for _ in 0 ..< 50 {
		n := gler.mount(ui, gler.col())
		gler.after(ui, 3_600_000, Rs_Msg.Go, owner = n)
		gler.remove(ui, n)
		gler.update(ui)
	}
	testing.expectf(t, len(ui.timers) <= 1, "%d timers of nodes that are gone", len(ui.timers))
}

// --- Recording ---

// A `key` command whose keys make events for the app is recorded once, as
// sent: the keys pressed after the app handled the first's are its own.
@(test)
review_system_recording_a_key_command_with_events :: proc(t: ^testing.T) {
	path := strings.clone(tmp_path("gler-review-key-%d.txt", os.get_pid()))
	defer delete(path)
	defer os.remove(path)
	ui := rs_ui(fmt.tprintf("record \"%s\"\nfocus #entry\nkey a enter b enter\nrecord stop\n", path))
	defer gler.destroy(ui)
	gler.mount(ui, gler.input(id = "entry"))
	for gler.wait(ui) do free_all(context.temp_allocator)
	testing.expect_value(t, gler.run_failure(ui), "")
	data, _ := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, string(data), "# Recorded by gler; replay with: APP run FILE\nsize 300 300\nfocus #entry\nkey a enter b enter\n")
}

// --- Control clients ---

@(private = "file")
Asker :: struct {
	path:  string,
	send:  string,
	got:   int,
	whole: bool, // what came ends with a whole reply to `quit`
}

@(private = "file")
run_asker :: proc(a: ^Asker) {
	fd := connect_socket(a.path)
	if fd == gler.NO_SOCKET do return
	defer gler.socket_close(fd)
	if !send_all(fd, a.send) do return
	time.sleep(200 * time.Millisecond) // it is slow to read
	got := make([dynamic]u8)
	defer delete(got)
	for {
		buf: [64 * 1024]u8
		n, res := receive(fd, buf[:])
		if res != .Data do break
		append(&got, ..buf[:n])
	}
	a.got = strings.count(string(got[:]), "\n")
	a.whole = strings.has_suffix(string(got[:]), "\n")
}

// A client pipelines commands and `quit` and is slow to read: it gets every
// reply whole before the app goes.
@(test)
review_system_quit_delivers_the_replies_before_it :: proc(t: ^testing.T) {
	path := tmp_path("gler-review-quit-%d.sock", os.get_pid())
	ui := rs_ui(control = path)
	gler.mount(ui, gler.text(strings.repeat("0123456789", 12_000, context.temp_allocator)))
	a := Asker{path = path, send = "tree\ntree\nquit\n"}
	th := thread.create_and_start_with_poly_data(&a, run_asker)
	for gler.wait(ui) do free_all(context.temp_allocator)
	gler.destroy(ui)
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, a.got, 3)
	testing.expect(t, a.whole, "the last reply was cut")
}

// A client whose connection broke is not waited for: what its `wait` held
// (a copy of the tree) goes with it, not when the wait would have ended.
@(test)
review_system_wait_of_a_broken_client_is_dropped :: proc(t: ^testing.T) {
	if ODIN_OS == .Darwin do return // a peer that is gone looks there like one done sending: its wait times out
	path := tmp_path("gler-review-wait-%d.sock", os.get_pid())
	ui := rs_ui(control = path)
	defer gler.destroy(ui)
	gler.mount(ui, gler.text("x"))
	for _ in 0 ..< 5 {
		fd := connect_socket(path)
		send_all(fd, "tree\nwait --timeout 3600 #nothing\n")
		gler.run_clock(ui)
		gler.after(ui, 30, Rs_Msg.Tick)
		gler.wait(ui)
		gler.socket_close(fd) // its reply to `tree` unread: the connection is reset
		gler.after(ui, 30, Rs_Msg.Tick)
		gler.wait(ui)
	}
	testing.expect_value(t, len(ui.control.clients), 0)
	testing.expect_value(t, len(ui.waiting), 0)
}

// Removing many nodes looks at the events queued once, not once a node, and
// keeps the ones about others in order.
@(test)
review_system_clearing_nodes_with_events_queued :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	N :: 12_000
	rows := make([]gler.Desc, N, context.temp_allocator)
	for &r in rows do r = gler.button("x", Rs_Msg.Go)
	list := gler.mount(ui, gler.col(children = rows))
	keep := gler.mount(ui, gler.button("keep", Rs_Msg.Tick))
	kids := gler.children(ui, list)
	for k in kids do append(&ui.events, gler.Event{kind = .Change, node = k})
	append(&ui.events, gler.Event{kind = .Key, node = kids[3]}, gler.Event{kind = .Change, node = keep}, gler.Event{kind = .Close_Request})
	start := time.tick_now()
	gler.clear_children(ui, list)
	took := time.tick_since(start)
	testing.expectf(t, took < 300 * time.Millisecond, "took %v", took)
	if testing.expect_value(t, len(ui.events), 3) {
		testing.expect_value(t, ui.events[0].kind, gler.Event_Kind.Key)
		testing.expect_value(t, ui.events[1].node, keep)
		testing.expect_value(t, ui.events[2].kind, gler.Event_Kind.Close_Request)
	}
}

// The rows of a list inside a widget come to the app together, not one a
// `wait`; those the widget fills itself do not come.
@(test)
review_system_list_in_a_widget_fills_at_once :: proc(t: ^testing.T) {
	State :: struct {fills: int}
	ui := gler.create({size = {300, 400}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = "scroll #l 500\nscroll #l 900"})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "a.css", "#l { height: 400px }")
	seen: State
	Seen :: struct {to: ^State}
	st := Seen{&seen}
	gler.mount(ui, gler.widget(gler.list(1000, 20, id = "l"), &st, proc(ui: ^gler.UI, node: gler.Node, s: ^Seen, ev: gler.Event) -> bool {
		if ev.kind == .Fill do s.to.fills += 1
		return ev.kind == .Fill && ev.index % 7 == 3 // some it fills itself
	}))
	waits, fills := 0, 0
	for gler.wait(ui) {
		waits += 1
		for ev in gler.poll(ui) do if ev.kind == .Fill {
			testing.expect(t, gler.is_valid(ui, ev.node) && ev.index % 7 != 3)
			fills += 1
			gler.add(ui, ev.node, gler.text(fmt.tprint(ev.index)))
		}
		free_all(context.temp_allocator)
	}
	testing.expectf(t, fills > 40 && seen.fills > fills, "%d of %d rows", fills, seen.fills)
	testing.expectf(t, waits < 12, "%d waits for %d rows", waits, fills)
}

// An app that quits by itself with commands left did not do what the file
// asks: the run fails, and says where. Quitting at the last one is fine.
@(test)
review_system_run_reports_an_app_that_quits_early :: proc(t: ^testing.T) {
	run :: proc(commands: string) -> string {
		ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = commands, commands_name = "f.txt"})
		defer gler.destroy(ui)
		gler.mount(ui, gler.col(children = {gler.button("Quit", Rs_Msg.Go, id = "end"), gler.button("x", Rs_Msg.Tick, id = "x")}))
		for gler.wait(ui) do for ev in gler.poll(ui) do if m, ok := gler.action(ev, Rs_Msg); ok && m == .Go do gler.quit(ui)
		return strings.clone(gler.run_failure(ui), context.temp_allocator)
	}
	testing.expect_value(t, run("click #x\nclick #end\n\n# later\nexpect #x y\nclick #x\n"), "f.txt:5: expect #x y: not run, nor the 1 after it: the app quit after 'click #end'")
	testing.expect_value(t, run("click #end\nclick #x"), "f.txt:2: click #x: not run: the app quit after 'click #end'")
	testing.expect_value(t, run("click #x\nclick #end\n\n"), "")
	testing.expect_value(t, run("window close\nclick #x"), "") // asked for, as
	testing.expect_value(t, run("quit\nclick #x"), "")
}

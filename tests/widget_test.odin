package gler_tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import "../gler"

@(private = "file")
App_Msg :: enum {Volume, Before, After, Closed, Row}

@(private = "file")
Part :: enum {Less, More, Close, Expired, Tick, Loaded}

// --- A stepper: keeps a value, reports each change with the app's enum. ---

@(private = "file")
Stepper :: struct {
	value:     int,
	label:     gler.Node,
	on_change: gler.Action,
}

@(private = "file")
stepper :: proc(value: int, on_change: $T, id := "") -> gler.Desc {
	s := new_clone(Stepper{value = value, on_change = gler.make_action(on_change)}, context.temp_allocator)
	return gler.widget(gler.row(id = id, children = {
		gler.button("-", Part.Less),
		gler.text(fmt.tprint(value), ref = &s.label),
		gler.button("+", Part.More),
	}), s, proc(ui: ^gler.UI, node: gler.Node, s: ^Stepper, ev: gler.Event) -> (consumed: bool) {
		part := gler.action(ev, Part) or_return
		#partial switch part {
		case .Less: s.value -= 1
		case .More: s.value += 1
		case:       return false
		}
		gler.set_text(ui, s.label, fmt.tprint(s.value))
		gler.raise(ui, node, s.on_change, s.value)
		return true
	})
}

@(private = "file")
stepper_set :: proc(ui: ^gler.UI, node: gler.Node, value: int) -> bool {
	s := gler.widget_state(ui, node, Stepper)
	if s == nil do return false
	s.value = value
	gler.set_text(ui, s.label, fmt.tprint(value))
	return true
}

@(private = "file")
widget_ui :: proc(commands: string) -> ^gler.UI {
	return gler.create({size = {300, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = commands, commands_name = "widget.txt"})
}

// Two steppers each keep their own state; the app gets its own enum about
// the widget's node, never the widget's parts; replies show what both did.
@(test)
widget_keeps_state_and_reports_to_the_app :: proc(t: ^testing.T) {
	ui := widget_ui(`
click "#a/button[1]"
expect "#a/text[0]" 4
expect #log "a 4"
click "#a/button[1]"
click "#b/button[0]"
expect "#a/text[0]" 5
expect "#b/text[0]" 9
expect #log "b 9"
`)
	defer gler.destroy(ui)
	a, b, log: gler.Node
	{
		desc := stepper(3, App_Msg.Volume, id = "a")
		desc.ref = &a
		other := stepper(10, App_Msg.Volume, id = "b")
		other.ref = &b
		gler.mount(ui, gler.col(children = {desc, other, gler.text("", id = "log", ref = &log)}))
	}
	seen := 0
	for gler.wait(ui) {
		for ev in gler.poll(ui) {
			if ev.kind != .Action do continue
			msg, ok := gler.action(ev, App_Msg)
			testing.expect(t, ok && msg == .Volume && (ev.node == a || ev.node == b), "only what the widget raised reaches the app")
			gler.set_text(ui, log, fmt.tprintf("%s %d", "a" if ev.node == a else "b", ev.action.data))
			seen += 1
		}
		free_all(context.temp_allocator)
	}
	testing.expect_value(t, gler.run_failure(ui), "")
	testing.expect_value(t, seen, 3)

	testing.expect(t, stepper_set(ui, a, 42))
	testing.expect_value(t, gler.get_text(ui, gler.widget_state(ui, a, Stepper).label), "42")
	testing.expect(t, gler.widget_state(ui, a, Toast) == nil, "another widget's state")
	testing.expect(t, gler.widget_state(ui, log, Stepper) == nil, "no widget")
	gler.remove(ui, a)
	testing.expect(t, !stepper_set(ui, a, 1), "a widget that is gone")
}

// --- A toast: goes by itself, on its timer or its close button. ---

@(private = "file")
Toast :: struct {
	text:    string, // owned
	ticks:   ^int,
	removed: ^int,
	closed:  gler.Action,
	heap:    runtime.Allocator,
}

@(private = "file")
toast_event :: proc(ui: ^gler.UI, node: gler.Node, s: ^Toast, ev: gler.Event) -> (consumed: bool) {
	part := gler.action(ev, Part) or_return
	#partial switch part {
	case .Tick:
		s.ticks^ += 1
	case .Close, .Expired:
		gler.raise(ui, node, s.closed, int(part))
		gler.remove(ui, node)
		if s.text == "" do s.removed^ = -100 // still there: freed only once this returns
	}
	return true
}

@(private = "file")
show_toast :: proc(ui: ^gler.UI, text, id: string, ticks, removed: ^int) -> gler.Node {
	s := new_clone(Toast{text = strings.clone(text), ticks = ticks, removed = removed, closed = gler.make_action(App_Msg.Closed), heap = context.allocator}, context.temp_allocator)
	node := gler.mount(ui, gler.widget(gler.row(id = id, children = {gler.text(text), gler.button("x", Part.Close)}), s, toast_event, proc(s: ^Toast) {
		s.removed^ += 1
		delete(s.text, s.heap)
	}))
	gler.after(ui, 1000, Part.Expired, owner = node)
	gler.every(ui, 100, Part.Tick, owner = node)
	return node
}

// A widget removes itself while it handles an event: its state is freed
// once, after the handler; its timers stop; what it raised still arrives.
@(test)
widget_removes_itself :: proc(t: ^testing.T) {
	ui := widget_ui(`
click "#one/button[0]"
expect --count 0 #one
clock step 250
expect #two
clock step 800
expect --count 0 #two
clock step 5000
`)
	defer gler.destroy(ui)
	ticks_one, ticks_two, removed, closed: int
	show_toast(ui, "First", "one", &ticks_one, &removed)
	show_toast(ui, "Second", "two", &ticks_two, &removed)
	for gler.wait(ui) {
		for ev in gler.poll(ui) {
			if ev.kind != .Action do continue
			msg, ok := gler.action(ev, App_Msg)
			testing.expect(t, ok && msg == .Closed)
			testing.expect_value(t, Part(ev.action.data), Part.Close if closed == 0 else Part.Expired)
			closed += 1
		}
		free_all(context.temp_allocator)
	}
	testing.expect_value(t, gler.run_failure(ui), "")
	testing.expect_value(t, closed, 2)
	testing.expect_value(t, removed, 2)
	testing.expect_value(t, ticks_one, 0)
	testing.expect(t, ticks_two >= 1)
}

// Destroying the UI cleans up the widgets still there, nested ones too.
@(test)
widget_is_cleaned_up_with_the_ui :: proc(t: ^testing.T) {
	ticks, removed: int
	ui := new_ui()
	show_toast(ui, "One", "one", &ticks, &removed)
	node := show_toast(ui, "Two", "two", &ticks, &removed)
	timer := gler.every(ui, 10, Part.Tick, owner = node)
	testing.expect(t, gler.is_timer_active(ui, timer))
	gler.remove(ui, node)
	testing.expect(t, !gler.is_timer_active(ui, timer), "its owner is gone")
	testing.expect_value(t, removed, 1)
	gler.destroy(ui)
	testing.expect_value(t, removed, 2)
}

// --- A loader: a thread of its own posts to it. ---

@(private = "file")
Loader :: struct {
	worker: ^Worker,
	status: gler.Node,
}

@(private = "file")
Worker :: struct {
	ui:     ^gler.UI,
	node:   gler.Node,
	thread: ^thread.Thread,
	posts:  int,
	joined: ^int,
	heap:   runtime.Allocator,
}

@(private = "file")
loader :: proc(ui: ^gler.UI, id: string, posts: int, joined: ^int) -> gler.Node {
	w := new_clone(Worker{ui = ui, posts = posts, joined = joined, heap = context.allocator})
	s := new_clone(Loader{worker = w}, context.temp_allocator)
	w.node = gler.mount(ui, gler.widget(gler.col(id = id, children = {gler.text("loading", ref = &s.status)}), s, proc(ui: ^gler.UI, node: gler.Node, s: ^Loader, ev: gler.Event) -> (consumed: bool) {
		part := gler.action(ev, Part) or_return
		if part != .Loaded do return false
		gler.set_text(ui, s.status, fmt.tprintf("loaded %d", ev.action.data))
		return true
	}, proc(s: ^Loader) {
		w := s.worker
		thread.join(w.thread) // it may be posting right now
		thread.destroy(w.thread)
		w.joined^ += 1
		free(w, w.heap)
	}))
	w.thread = thread.create_and_start_with_poly_data(w, proc(w: ^Worker) {
		for k in 1 ..= w.posts {
			time.sleep(time.Millisecond)
			gler.post(w.ui, Part.Loaded, k, owner = w.node)
		}
	})
	return w.node
}

// A thread's posts reach the widget that owns them; one removed meanwhile
// gets none, and nobody else does.
@(test)
widget_gets_its_threads_posts :: proc(t: ^testing.T) {
	ui := widget_ui(`
click #drop
wait "#kept/text[0]" "loaded 30"
expect --count 0 #dropped
`)
	joined: int
	loader(ui, "kept", 30, &joined)
	dropped := loader(ui, "dropped", 30, &joined)
	gler.mount(ui, gler.button("Drop", App_Msg.Before, id = "drop"))
	for gler.wait(ui) {
		for ev in gler.poll(ui) {
			if ev.kind != .Action do continue
			msg, ok := gler.action(ev, App_Msg)
			testing.expect(t, ok && msg == .Before, "a widget's post reached the app")
			if ok do gler.remove(ui, dropped)
		}
		free_all(context.temp_allocator)
	}
	testing.expect_value(t, gler.run_failure(ui), "")
	testing.expect_value(t, joined, 1)
	loader(ui, "late", 5, &joined) // still posting as the UI goes
	gler.destroy(ui)
	testing.expect_value(t, joined, 3)
}

// --- Routing ---

@(private = "file")
Probe :: struct {
	name:    string, // static
	log:     ^strings.Builder,
	consume: bool,
	remove:  ^gler.Node, // removed when it handles an Action
}

@(private = "file")
probe :: proc(name: string, log: ^strings.Builder, consume: bool, children: []gler.Desc, remove: ^gler.Node = nil, id := "") -> gler.Desc {
	s := new_clone(Probe{name, log, consume, remove}, context.temp_allocator)
	return gler.widget(gler.col(id = id, children = children), s, proc(ui: ^gler.UI, node: gler.Node, s: ^Probe, ev: gler.Event) -> (consumed: bool) {
		if ev.kind != .Action && ev.kind != .Key do return false
		if ev.kind == .Key do fmt.sbprintf(s.log, "%s:%v ", s.name, ev.key)
		else do fmt.sbprintf(s.log, "%s:%s ", s.name, ev.action.name)
		if ev.kind == .Action && s.remove != nil do gler.remove(ui, s.remove^)
		return s.consume
	})
}

// Runs what is queued, logging what the app gets.
@(private = "file")
drain :: proc(ui: ^gler.UI, log: ^strings.Builder) {
	for gler.wait(ui) {
		for ev in gler.poll(ui) {
			if ev.kind == .Action do fmt.sbprintf(log, "app:%s ", ev.action.name)
			if ev.kind == .Key do fmt.sbprintf(log, "app:%v ", ev.key)
		}
	}
}

// The app and the widgets handle events in the order they came, though the
// app gets them in batches.
@(test)
widget_events_keep_their_order :: proc(t: ^testing.T) {
	log := strings.builder_make()
	defer strings.builder_destroy(&log)
	ui := new_ui()
	defer gler.destroy(ui)
	before, inside, after, open, inner: gler.Node
	gler.mount(ui, gler.col(children = {
		gler.button("b", App_Msg.Before, ref = &before),
		probe("w", &log, true, {gler.button("i", Part.More, ref = &inside)}),
		probe("v", &log, false, {gler.button("o", App_Msg.Row, ref = &open)}),
		probe("outer", &log, true, {stepper(1, App_Msg.Volume, id = "nested")}, id = "outer"),
		gler.button("a", App_Msg.After, ref = &after),
	}))
	for n in ([]gler.Node{before, inside, after, before, open, after}) do gler.click(ui, n)
	drain(ui, &log)
	testing.expect_value(t, strings.to_string(log), "app:Before w:More app:After app:Before v:Row app:Row app:After ")

	// What an inner widget raises goes to the one around it, not to itself;
	// keys go from the focused node outwards.
	strings.builder_reset(&log)
	nodes, _ := gler.find_all(ui, "#nested > button:last-child", 1, context.temp_allocator)
	inner = nodes[0]
	gler.click(ui, inner)
	drain(ui, &log)
	gler.key_down(ui, .F2)
	gler.focus(ui, open)
	gler.key_down(ui, .F3)
	drain(ui, &log)
	testing.expect_value(t, strings.to_string(log), "outer:Volume outer:F2 v:F3 app:F3 ")
}

// A handler removes a node that has events queued, and stops being asked
// when it removed the widget around it.
@(test)
widget_removes_others :: proc(t: ^testing.T) {
	log := strings.builder_make()
	defer strings.builder_destroy(&log)
	ui := new_ui()
	defer gler.destroy(ui)
	outer, sibling, inside, after: gler.Node
	around := probe("outer", &log, false, {probe("inner", &log, false, {gler.button("i", Part.More, ref = &inside)}, &outer)})
	around.ref = &outer
	gler.mount(ui, gler.col(children = {
		around,
		gler.button("s", App_Msg.Before, ref = &sibling),
		gler.button("a", App_Msg.After, ref = &after),
	}))
	gler.click(ui, inside)
	gler.click(ui, inside) // dropped with its node
	gler.click(ui, after)
	drain(ui, &log)
	testing.expect_value(t, strings.to_string(log), "inner:More app:After ")
	testing.expect(t, !gler.is_valid(ui, outer) && !gler.is_valid(ui, inside) && gler.is_valid(ui, sibling))
}

// A widget busy with its own timer never comes back to the app, and still
// lets commands run and the loop end.
@(test)
widget_timer_does_not_starve_the_loop :: proc(t: ^testing.T) {
	ui := widget_ui("clock run\nclick \"#s/button[1]\"\nwait --timeout 3 --not \"#s/text[0]\" 2\nexpect \"#s/text[0]\" 2\n")
	defer gler.destroy(ui)
	gler.mount(ui, stepper(1, App_Msg.Volume, id = "s"))
	log := strings.builder_make()
	defer strings.builder_destroy(&log)
	slow := gler.mount(ui, gler.widget(gler.col(), new_clone(Probe{}, context.temp_allocator), proc(ui: ^gler.UI, node: gler.Node, s: ^Probe, ev: gler.Event) -> bool {
		time.sleep(3 * time.Millisecond) // three intervals
		return true
	}))
	gler.run_clock(ui)
	gler.every(ui, 1, Part.Tick, owner = slow)
	time.sleep(3 * time.Millisecond)
	start := time.tick_now()
	drain(ui, &log)
	testing.expect(t, time.tick_since(start) < 20 * time.Second)
	testing.expectf(t, strings.contains(gler.run_failure(ui), "widget.txt:3: wait"), "%q", gler.run_failure(ui)) // the text stays 2: the wait ran out
	testing.expect_value(t, strings.to_string(log), "app:Volume ")
}

// --- A pane whose divider is dragged: what a Desc cannot say, its on_mount does. ---

@(private = "file")
Pane :: struct {
	width:   f32,
	divider: gler.Node,
	mounted: ^[dynamic]string,
	name:    string,
}

@(private = "file")
pane :: proc(name: string, mounted: ^[dynamic]string, children: []gler.Desc = nil) -> gler.Desc {
	p := new_clone(Pane{width = 120, mounted = mounted, name = name}, context.temp_allocator)
	parts := make([dynamic]gler.Desc, context.temp_allocator)
	append(&parts, gler.col(id = strings.concatenate({name, "-divider"}, context.temp_allocator), ref = &p.divider))
	append(&parts, ..children)
	return gler.widget(gler.col(id = name, class = "pane", children = parts[:]), p, proc(ui: ^gler.UI, node: gler.Node, p: ^Pane, ev: gler.Event) -> (consumed: bool) {
		if ev.node != p.divider || ev.kind != .Pointer_Move do return false
		p.width = ev.pos.x
		gler.set_var(ui, node, "--pane", fmt.tprintf("%vpx", p.width))
		return true
	}, on_mount = proc(ui: ^gler.UI, node: gler.Node, p: ^Pane) {
		gler.set_track_pointer(ui, p.divider, true)
		gler.set_var(ui, node, "--pane", fmt.tprintf("%vpx", p.width))
		append(p.mounted, p.name)
		// The tree is whole: it may ask for a layout, and mount more.
		if p.name == "outer" {
			assert(gler.focus(ui, gler.find(ui, "field")))
			gler.add(ui, node, pane("late", p.mounted))
		}
	})
}

// `on_mount` runs once the whole mount is built, parts before what holds
// them, also for a widget another one's on_mount adds; the first layout
// already has what it set.
@(test)
widget_mounts_ready :: proc(t: ^testing.T) {
	ui := widget_ui(`
expect #inner
drag #inner-divider --by 30 0
`)
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "t.css", ".pane { width: var(--pane, 1px); height: 40px; align-self: start } #inner-divider { height: 10px }")
	mounted := make([dynamic]string)
	defer delete(mounted)
	gler.mount(ui, gler.col(children = {
		pane("outer", &mounted, {pane("inner", &mounted)}),
		gler.input(id = "field", labelled_by = "outer"),
	}))
	testing.expect_value(t, strings.join(mounted[:], " ", context.temp_allocator), "inner outer late")
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "inner")).w, 120)
	for gler.wait(ui) do free_all(context.temp_allocator)
	testing.expect_value(t, gler.run_failure(ui), "")
	testing.expect(t, gler.widget_state(ui, gler.find(ui, "inner"), Pane).width > 60)
}

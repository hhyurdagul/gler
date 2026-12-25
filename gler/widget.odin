package gler

import "base:intrinsics"
import "base:runtime"
import "core:mem"

// Widgets composed of Gler's nodes (a stepper, a toast, a date picker: what
// a UI kit adds to the built-in controls). `widget` ties state, an event
// handler and a cleanup to the node a Desc becomes, so the app uses it like a
// built-in control: nothing to forward to it, nothing to free.
//
// An event goes to the nearest widget its node is in, then to the widgets
// around that one, then to the app, until one consumes it. Events keep their
// order: the app handles what came before a widget's event first.
//
//	Stepper :: struct {
//		value:     int,
//		label:     gler.Node,
//		on_change: gler.Action,
//	}
//
//	stepper :: proc(value: int, on_change: $T) -> gler.Desc {
//		s := new_clone(Stepper{value = value, on_change = gler.make_action(on_change)}, context.temp_allocator)
//		return gler.widget(gler.row(children = {
//			gler.button("−", Part.Less),
//			gler.text(fmt.tprint(value), ref = &s.label),
//			gler.button("+", Part.More),
//		}), s, stepper_event)
//	}
//
//	stepper_event :: proc(ui: ^gler.UI, node: gler.Node, s: ^Stepper, ev: gler.Event) -> (consumed: bool) {
//		part := gler.action(ev, Part) or_return
//		s.value += 1 if part == .More else -1
//		gler.set_text(ui, s.label, fmt.tprint(s.value))
//		gler.raise(ui, node, s.on_change, s.value)
//		return true
//	}

// What a Desc carries of its widget until it is built.
@(private)
Widget_Desc :: struct {
	type:      typeid,
	size:      int,
	state:     rawptr, // Desc: the maker's, in temp memory; Widget: the copy the widget keeps
	on_event:  proc(ui: ^UI, node: Node, state: rawptr, ev: Event) -> bool,
	on_remove: proc(state: rawptr),
	on_mount:  proc(ui: ^UI, node: Node, state: rawptr),
}

// A built widget, at its node's `Node_Ext.widget`: one allocation, its
// state right behind it.
@(private)
Widget :: struct #align (WIDGET_ALIGN) {
	using desc: Widget_Desc,
	running:    bool, // its on_event is being called...
	gone:       bool, // ...and removed its node: freed when that returns
}

@(private)
WIDGET_ALIGN :: 16

// Makes the node `desc` becomes a widget. `state` must live until `desc` is
// built (make it with `context.temp_allocator`): it is copied then, after the
// children, so `ref`s that point into it are filled in. The copy has a fixed
// address; what its strings and slices point to stays the maker's to
// allocate and, in `on_remove`, to free.
//
// `on_event` handles the events of `node` (the widget's own) and of what is
// in it, and returns whether that was all: an event it does not consume goes
// on to the widget around it, or to the app. It may remove `node`: `state`
// then stays valid until it returns. It should not return true for what it
// does not know, such as keys (`Key` events come from the focused node).
//
// `on_remove` is called once, when the node is removed or the UI destroyed:
// it frees what the state owns, and ends the threads that `post` to the
// widget. The tree is changing under it, so it must not touch the UI.
//
// `on_mount` is called once, when the `mount` or `add` that built the node
// has built all of it, for what a Desc cannot say: the widget's first
// `set_var`, `set_track_pointer`, `set_tab_stop` or `every`. A widget's
// parts come before it. It must not remove `node`.
widget :: proc(desc: Desc, state: ^$T, on_event: proc(ui: ^UI, node: Node, state: ^T, ev: Event) -> (consumed: bool), on_remove: proc(state: ^T) = nil, on_mount: proc(ui: ^UI, node: Node, state: ^T) = nil, loc := #caller_location) -> Desc where align_of(T) <= WIDGET_ALIGN {
	assert(desc.widget == nil, "gler: this node is a widget already (put it in a col to wrap it)", loc)
	d := desc
	d.widget = new_clone(Widget_Desc{type = T, size = size_of(T), state = state, on_event = auto_cast transmute(rawptr)on_event, on_remove = auto_cast transmute(rawptr)on_remove, on_mount = auto_cast transmute(rawptr)on_mount}, context.temp_allocator)
	return d
}

// The state of the widget at `node`, nil when the node is gone, is no widget
// or one with other state: what a kit's own procedures (`stepper_set(ui,
// node, 5)`) work on.
widget_state :: proc(ui: ^UI, node: Node, $T: typeid) -> ^T {
	if !is_valid(ui, node) do return nil
	w := node_ext(ui, node.index).widget
	return (^T)(w.state) if w != nil && w.type == T else nil
}

// Reports `action` (`make_action(msg)`: the app's enum value the widget was
// made with) from the widget at `node`, with `data` as `ev.action.data` (else
// the action's own): an
// Action event about `node`, for the widgets around it and then the app. Does
// nothing for the zero Action. The event stays when the widget removes itself
// right after; its node is gone then, and only the app gets it.
raise :: proc(ui: ^UI, node: Node, action: Action, data: Maybe(int) = nil, loc := #caller_location) {
	index_of(ui, node, loc)
	if action.type == nil do return
	a := action
	a.data = data.? or_else action.data
	append(&ui.events, Event{kind = .Action, node = node, action = a, source = .Widget})
}

// Gives node `i` the widget its Desc carries.
@(private)
widget_attach :: proc(ui: ^UI, i: u32, d: ^Widget_Desc) {
	raw, _ := mem.alloc(size_of(Widget) + d.size, WIDGET_ALIGN, ui.allocator)
	w := (^Widget)(raw)
	w.desc = d^
	w.state = rawptr(uintptr(raw) + size_of(Widget))
	intrinsics.mem_copy_non_overlapping(w.state, d.state, d.size)
	make_ext(ui, i).widget = w
	ui.widgets += 1
	if w.on_mount != nil {
		if ui.mounting == nil do ui.mounting = make([dynamic]Node, ui.allocator)
		append(&ui.mounting, handle(ui, i))
	}
}

// Tells the widgets a mount built (`ui.mounting` from `from` on) that they
// are there. One may mount others, which that mount tells: it leaves the list
// as it found it.
@(private)
widgets_mounted :: proc(ui: ^UI, from: int, loc := #caller_location) {
	for k := from; k < len(ui.mounting); k += 1 {
		node := ui.mounting[k]
		if !is_valid(ui, node) do continue // one told before it removed it
		w := node_ext(ui, node.index).widget
		w.on_mount(ui, node, w.state)
		assert(is_valid(ui, node), "gler: a widget's on_mount removed it", loc)
	}
	resize(&ui.mounting, from)
}

// Frees a widget whose node goes: at once, or once its handler returned.
@(private)
widget_free :: proc(ui: ^UI, w: ^Widget) {
	if w.running {
		w.gone = true
		return
	}
	if w.on_remove != nil do w.on_remove(w.state)
	mem.free_with_size(w, size_of(Widget) + w.size, ui.allocator)
	ui.widgets -= 1
}

// Every widget's cleanup, before `destroy` takes anything else down: its
// threads may still post.
@(private)
widgets_destroy :: proc(ui: ^UI) {
	if ui.widgets == 0 do return
	for &x in ui.exts do if x.widget != nil {
		widget_free(ui, x.widget)
		x.widget = nil
	}
}

// The first widget `ev` goes to, 0 for none (the app's). What a widget
// raised goes to the ones around it.
@(private)
widget_for :: proc(ui: ^UI, ev: Event) -> u32 {
	if !is_valid(ui, ev.node) do return 0
	n := ev.node.index
	if ev.source == .Widget do n = ui.nodes[n].parent
	for n != 0 && node_ext(ui, n).widget == nil do n = ui.nodes[n].parent
	return n
}

// Hands `ev` to the widget at `first` and the ones around it until one
// consumes it, or it is gone after handling it, or the event's node is.
@(private)
widget_dispatch :: proc(ui: ^UI, first: u32, ev: Event) -> (consumed: bool) {
	for n := first; n != 0; n = ui.nodes[n].parent {
		w := node_ext(ui, n).widget
		if w == nil do continue
		w.running = true
		consumed = w.on_event(ui, handle(ui, n), w.state, ev)
		w.running = false
		if w.gone {
			widget_free(ui, w)
			return true
		}
		if consumed || (event_goes_with_node(ev) && !is_valid(ui, ev.node)) do return true
	}
	return false
}

// `take_batch` for a UI with widgets: gives them their events and moves the
// app's to the batch, up to the first widget's event after one of the app's
// (the next batch starts there). Rows to fill are the exception: a widget may
// see the next one before the app filled the last, or a list inside a widget
// would get one row a batch, each with an update. Whether the app has any.
@(private)
widgets_take_batch :: proc(ui: ^UI) -> bool {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD() // the handlers' (the app frees its own after each batch)
	// Handlers raise events and drop queued ones (removing a node): what was
	// taken stays in place, blank, until the end, so the rest keeps its place.
	taken := 0
	queued := len(ui.events)
	mixed := false
	for taken < len(ui.events) {
		ev := ui.events[taken]
		w := widget_for(ui, ev)
		if w != 0 && len(ui.batch) > 0 {
			if ev.kind != .Fill || ui.batch[len(ui.batch) - 1].kind != .Fill do break
			mixed = true
		}
		// A timer fired (or a thread posted) since, in an `update` a handler ran:
		// one slower than its timer would never end this.
		if taken >= queued && background_events_only(ui.events[taken:][:1]) do break
		ui.events[taken] = {}
		taken += 1
		if ev.kind == .Action && ev.action.type == nil do continue // a stopped timer's
		when GLER_TOOLING do if len(ui.pending) > 0 do log_event(ui, event_text(ui, ev), ev.kind)
		if w != 0 && widget_dispatch(ui, w, ev) do free_event(ui, ev)
		else do append(&ui.batch, ev)
	}
	remove_range(&ui.events, 0, taken)
	// A widget may have removed a row the app was to fill.
	if mixed do #reverse for ev, k in ui.batch do if ev.node != {} && !is_valid(ui, ev.node) && event_goes_with_node(ev) {
		free_event(ui, ev)
		ordered_remove(&ui.batch, k)
	}
	return len(ui.batch) > 0
}

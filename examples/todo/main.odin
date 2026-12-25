package todo

import "core:fmt"
import "core:strings"
import "../../gler"

// A todo list: type in the field, press Enter (or click Add); Escape clears
// the field; the checkbox marks an item done, × removes it; the dropdown
// shows all, active or done items. Everything works from the keyboard too:
// Tab moves between the field, Add, the checkboxes, the remove buttons and
// the filter.

Msg :: enum {
	Add,
	Remove,
}

STYLE :: #load("todo.css", string)

FILTERS := []string{"All", "Active", "Done"}

App :: struct {
	ui:      ^gler.UI,
	entry:   gler.Node,
	add:     gler.Node,
	items:   gler.Node,
	count:   gler.Node,
	filter:  gler.Node,
	next_id: int,
}

main :: proc() {
	ui := gler.create({title = "Todo", size = {420, 480}})
	gler.add_stylesheet(ui, "todo.css", STYLE)

	app := App{ui = ui}
	// For assistive technology: the page's main part, a heading, and the
	// count as a status that is read when it changes; an empty Enter marks
	// the field invalid and says so at once (`announce`).
	gler.mount(ui, gler.col(id = "root", role = .Main, children = {
		gler.heading("Todo", 1, id = "title"),
		gler.row(id = "new", children = {
			gler.input(id = "entry", placeholder = "What needs doing?", label = "New todo", required = true, ref = &app.entry),
			gler.button("Add", Msg.Add, id = "add", disabled = true, ref = &app.add),
		}),
		gler.col(id = "items", ref = &app.items),
		gler.row(id = "footer", children = {
			gler.text("0 items", id = "count", role = .Status, ref = &app.count),
			gler.dropdown(FILTERS, id = "filter", label = "Show", ref = &app.filter),
		}),
	}))
	gler.focus(ui, app.entry)
	gler.loop(ui, app, handle)
}

handle :: proc(ui: ^gler.UI, app: ^App, events: []gler.Event) {
	for ev in events {
		// An earlier event of this batch may have removed the event's node
		// (two presses of one × in a row: the first removes its item).
		if !gler.is_valid(ui, ev.node) do continue
		#partial switch ev.kind {
		case .Change:
			if ev.node == app.entry {
				gler.set_invalid(ui, app.entry, false)
				gler.set_disabled(ui, app.add, strings.trim_space(gler.get_text(ui, app.entry)) == "")
			} else if ev.node == app.filter {
				apply_filter(app)
			} else { // an item's checkbox
				row, _ := gler.parent(ui, ev.node)
				gler.set_class(ui, row, "completed", gler.is_checked(ui, ev.node))
				apply_filter(app)
			}
		case .Submit:
			add_item(app)
		case .Action:
			msg := gler.action(ev, Msg) or_continue
			switch msg {
			case .Add:
				add_item(app)
			case .Remove:
				row, _ := gler.parent(ui, ev.node)
				gler.remove(ui, row)
			}
		case .Key:
			if f, ok := gler.focused(ui); ok && f == app.entry && gler.is_key(ev, .Escape) {
				gler.set_text(ui, app.entry, "")
				gler.set_invalid(ui, app.entry, false)
				gler.set_disabled(ui, app.add, true)
			}
		case .Close, .Fill: // no dialogs or lists here
		}
	}
	n := gler.child_count(ui, app.items)
	gler.set_text(ui, app.count, fmt.tprintf("%d item%s", n, "" if n == 1 else "s"))
}

add_item :: proc(app: ^App) {
	text := strings.trim_space(gler.get_text(app.ui, app.entry))
	if text == "" {
		gler.set_invalid(app.ui, app.entry, true)
		gler.announce(app.ui, "Type what needs doing first", .Assertive)
		return
	}
	app.next_id += 1
	// Names for assistive technology: the checkbox's is the item's text.
	id := fmt.tprintf("item-%d", app.next_id)
	label := fmt.tprintf("%s-label", id)
	gler.add(app.ui, app.items, gler.row(id = id, class = "item", children = {
		gler.checkbox("", class = "done", labelled_by = label),
		gler.text(text, id = label, class = "label"),
		gler.button("×", Msg.Remove, class = "remove", label = fmt.tprintf("Remove %s", text)),
	}))
	gler.set_text(app.ui, app.entry, "")
	gler.set_disabled(app.ui, app.add, true)
	gler.focus(app.ui, app.entry) // clicking Add moved focus to the button
	apply_filter(app)
}

// Hides the items the filter leaves out (class `filtered`).
apply_filter :: proc(app: ^App) {
	mode := gler.selected_index(app.ui, app.filter)
	for row in gler.children(app.ui, app.items) {
		done := gler.has_class(app.ui, row, "completed")
		gler.set_class(app.ui, row, "filtered", mode == 1 && done || mode == 2 && !done)
	}
}

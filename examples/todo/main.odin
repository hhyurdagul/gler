package todo

import "core:fmt"
import "core:strings"
import sk "../../skald"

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
	ui:      ^sk.UI,
	entry:   sk.Node,
	add:     sk.Node,
	items:   sk.Node,
	count:   sk.Node,
	filter:  sk.Node,
	next_id: int,
}

main :: proc() {
	ui := sk.create({title = "Todo", size = {420, 480}})
	sk.add_stylesheet(ui, "todo.css", STYLE)

	app := App{ui = ui}
	// For assistive technology: the page's main part, a heading, and the
	// count as a status that is read when it changes; an empty Enter marks
	// the field invalid and says so at once (`announce`).
	sk.mount(ui, sk.col(id = "root", role = .Main, children = {
		sk.heading("Todo", 1, id = "title"),
		sk.row(id = "new", children = {
			sk.input(id = "entry", placeholder = "What needs doing?", label = "New todo", required = true, ref = &app.entry),
			sk.button("Add", Msg.Add, id = "add", disabled = true, ref = &app.add),
		}),
		sk.col(id = "items", ref = &app.items),
		sk.row(id = "footer", children = {
			sk.text("0 items", id = "count", role = .Status, ref = &app.count),
			sk.dropdown(FILTERS, id = "filter", label = "Show", ref = &app.filter),
		}),
	}))
	sk.focus(ui, app.entry)
	sk.loop(ui, app, handle)
}

handle :: proc(ui: ^sk.UI, app: ^App, events: []sk.Event) {
	for ev in events {
		// An earlier event of this batch may have removed the event's node
		// (two presses of one × in a row: the first removes its item).
		if !sk.is_valid(ui, ev.node) do continue
		#partial switch ev.kind {
		case .Change:
			if ev.node == app.entry {
				sk.set_invalid(ui, app.entry, false)
				sk.set_disabled(ui, app.add, strings.trim_space(sk.get_text(ui, app.entry)) == "")
			} else if ev.node == app.filter {
				apply_filter(app)
			} else { // an item's checkbox
				row, _ := sk.parent(ui, ev.node)
				sk.set_class(ui, row, "completed", sk.is_checked(ui, ev.node))
				apply_filter(app)
			}
		case .Submit:
			add_item(app)
		case .Action:
			msg := sk.action(ev, Msg) or_continue
			switch msg {
			case .Add:
				add_item(app)
			case .Remove:
				row, _ := sk.parent(ui, ev.node)
				sk.remove(ui, row)
			}
		case .Key:
			if f, ok := sk.focused(ui); ok && f == app.entry && sk.is_key(ev, .Escape) {
				sk.set_text(ui, app.entry, "")
				sk.set_invalid(ui, app.entry, false)
				sk.set_disabled(ui, app.add, true)
			}
		case .Close, .Fill: // no dialogs or lists here
		}
	}
	n := sk.child_count(ui, app.items)
	sk.set_text(ui, app.count, fmt.tprintf("%d item%s", n, "" if n == 1 else "s"))
}

add_item :: proc(app: ^App) {
	text := strings.trim_space(sk.get_text(app.ui, app.entry))
	if text == "" {
		sk.set_invalid(app.ui, app.entry, true)
		sk.announce(app.ui, "Type what needs doing first", .Assertive)
		return
	}
	app.next_id += 1
	// Names for assistive technology: the checkbox's is the item's text.
	id := fmt.tprintf("item-%d", app.next_id)
	label := fmt.tprintf("%s-label", id)
	sk.add(app.ui, app.items, sk.row(id = id, class = "item", children = {
		sk.checkbox("", class = "done", labelled_by = label),
		sk.text(text, id = label, class = "label"),
		sk.button("×", Msg.Remove, class = "remove", label = fmt.tprintf("Remove %s", text)),
	}))
	sk.set_text(app.ui, app.entry, "")
	sk.set_disabled(app.ui, app.add, true)
	sk.focus(app.ui, app.entry) // clicking Add moved focus to the button
	apply_filter(app)
}

// Hides the items the filter leaves out (class `filtered`).
apply_filter :: proc(app: ^App) {
	mode := sk.selected_index(app.ui, app.filter)
	for row in sk.children(app.ui, app.items) {
		done := sk.has_class(app.ui, row, "completed")
		sk.set_class(app.ui, row, "filtered", mode == 1 && done || mode == 2 && !done)
	}
}

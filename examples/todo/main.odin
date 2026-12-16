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

	sk.mount(ui, sk.col(id = "root", children = {
		sk.text("Todo", id = "title"),
		sk.row(id = "new", children = {
			sk.input(id = "entry", placeholder = "What needs doing?", label = "New todo"),
			sk.button("Add", Msg.Add, id = "add", disabled = true),
		}),
		sk.col(id = "items"),
		sk.row(id = "footer", children = {
			sk.text("0 items", id = "count"),
			sk.dropdown(FILTERS, id = "filter", label = "Show"),
		}),
	}))
	app := App {
		ui     = ui,
		entry  = sk.find(ui, "entry"),
		add    = sk.find(ui, "add"),
		items  = sk.find(ui, "items"),
		count  = sk.find(ui, "count"),
		filter = sk.find(ui, "filter"),
	}
	sk.focus(ui, app.entry)
	sk.loop(ui, app, handle)
}

handle :: proc(ui: ^sk.UI, app: ^App, events: []sk.Event) {
	for ev in events {
		// An earlier event of this batch may have removed the event's node
		// (two presses of one × in a row: the first removes its item).
		if !sk.valid(ui, ev.node) do continue
		switch ev.kind {
		case .Change:
			if ev.node == app.entry {
				sk.set_disabled(ui, app.add, strings.trim_space(sk.get_text(ui, app.entry)) == "")
			} else if ev.node == app.filter {
				apply_filter(app)
			} else { // an item's checkbox
				row, _ := sk.parent(ui, ev.node)
				sk.set_class(ui, row, "completed", sk.checked(ui, ev.node))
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
				sk.set_disabled(ui, app.add, true)
			}
		case .Close, .Fill: // no dialogs or lists here
		}
	}
	n := len(sk.children(ui, app.items))
	sk.set_text(ui, app.count, fmt.tprintf("%d item%s", n, "" if n == 1 else "s"))
}

add_item :: proc(app: ^App) {
	text := strings.trim_space(sk.get_text(app.ui, app.entry))
	if text == "" do return
	app.next_id += 1
	row := sk.add(app.ui, app.items, sk.row(id = fmt.tprintf("item-%d", app.next_id), class = "item", children = {
		sk.checkbox("", class = "done"),
		sk.text(text, class = "label"),
		sk.button("×", Msg.Remove, class = "remove"),
	}))
	// Names for assistive technology: the checkbox's is the item's text.
	kids := sk.children(app.ui, row)
	sk.set_labelled_by(app.ui, kids[0], kids[1])
	sk.set_label(app.ui, kids[2], fmt.tprintf("Remove %s", text))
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

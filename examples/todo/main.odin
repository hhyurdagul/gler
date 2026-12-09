package todo

import "core:fmt"
import "core:strings"
import sk "../../skald"

// A todo list: type in the field, press Enter (or click Add); Escape clears
// the field; × removes an item. Everything works from the keyboard too: Tab
// moves between the field, Add and the remove buttons.

Msg :: enum {
	Add,
	Remove,
}

STYLE :: #load("todo.css", string)

App :: struct {
	ui:      ^sk.UI,
	entry:   sk.Node,
	add:     sk.Node,
	items:   sk.Node,
	count:   sk.Node,
	next_id: int,
}

main :: proc() {
	ui := sk.create({title = "Todo", size = {420, 480}})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "todo.css", STYLE)

	sk.mount(ui, sk.col(id = "root", children = {
		sk.text("Todo", id = "title"),
		sk.row(id = "new", children = {
			sk.input(id = "entry", placeholder = "What needs doing?"),
			sk.button("Add", Msg.Add, id = "add", disabled = true),
		}),
		sk.col(id = "items"),
		sk.text("0 items", id = "count"),
	}))
	app := App {
		ui    = ui,
		entry = sk.find(ui, "entry"),
		add   = sk.find(ui, "add"),
		items = sk.find(ui, "items"),
		count = sk.find(ui, "count"),
	}
	sk.focus(ui, app.entry)

	for sk.wait(ui) {
		defer free_all(context.temp_allocator)

		for ev in sk.poll(ui) {
			switch ev.kind {
			case .Change:
				sk.set_disabled(ui, app.add, strings.trim_space(sk.get_text(ui, app.entry)) == "")
			case .Submit:
				add_item(&app)
			case .Action:
				msg := sk.action(ev, Msg) or_continue
				switch msg {
				case .Add:
					add_item(&app)
				case .Remove:
					row, _ := sk.parent(ui, ev.node)
					sk.remove(ui, row)
				}
			case .Key:
				if sk.is_key(ev, .Escape) {
					sk.set_text(ui, app.entry, "")
					sk.set_disabled(ui, app.add, true)
				}
			}
		}
		n := len(sk.children(ui, app.items))
		sk.set_text(ui, app.count, fmt.tprintf("%d item%s", n, "" if n == 1 else "s"))
	}
}

add_item :: proc(app: ^App) {
	text := strings.trim_space(sk.get_text(app.ui, app.entry))
	if text == "" do return
	app.next_id += 1
	sk.add(app.ui, app.items, sk.row(id = fmt.tprintf("item-%d", app.next_id), class = "item", children = {
		sk.text(text, class = "label"),
		sk.button("×", Msg.Remove, class = "remove"),
	}))
	sk.set_text(app.ui, app.entry, "")
	sk.set_disabled(app.ui, app.add, true)
	sk.focus(app.ui, app.entry) // clicking Add moved focus to the button
}

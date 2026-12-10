package widgets

import "core:fmt"
import sk "../../skald"

// A gallery of Skald's controls on the built-in (UA) look: each tab shows a
// group of widgets, and the app reacts to their Change events.

STYLE :: #load("widgets.css", string)

SIZES := []string{"Small", "Medium", "Large"}

App :: struct {
	volume:       sk.Node,
	volume_value: sk.Node,
	size:         sk.Node,
	summary:      sk.Node,
}

main :: proc() {
	ui := sk.create({title = "Widgets", size = {520, 420}})
	sk.add_stylesheet(ui, "widgets.css", STYLE)

	sk.mount(ui, sk.col(id = "root", children = {
		sk.tabs({"Controls", "About"}, {
			sk.col(id = "controls", children = {
				sk.row(class = "field", children = {
					sk.text("Volume", class = "label"),
					sk.slider(40, id = "volume"),
					sk.text("40", id = "volume-value"),
				}),
				sk.row(class = "field", children = {
					sk.text("Size", class = "label"),
					sk.radio_group(SIZES, selected = 1, id = "size"),
				}),
				sk.text("Medium, volume 40", id = "summary"),
			}),
			sk.col(id = "about", children = {
				sk.text("Every control here is a node: agents see it in `tree` and drive it with commands.", class = "note"),
			}),
		}, id = "tabs"),
	}))

	app := App {
		volume       = sk.find(ui, "volume"),
		volume_value = sk.find(ui, "volume-value"),
		size         = sk.find(ui, "size"),
		summary      = sk.find(ui, "summary"),
	}
	sk.loop(ui, app, proc(ui: ^sk.UI, app: ^App, events: []sk.Event) {
		for ev in events {
			if ev.kind != .Change do continue
			if ev.node == app.volume do sk.set_text(ui, app.volume_value, sk.get_text(ui, app.volume))
			sk.set_text(ui, app.summary, summary(ui, app))
		}
	})
}

summary :: proc(ui: ^sk.UI, app: ^App) -> string {
	return fmt.tprintf("%s, volume %s", sk.get_text(ui, app.size), sk.get_text(ui, app.volume))
}

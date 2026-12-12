package widgets

import "core:fmt"
import sk "../../skald"

// A gallery of Skald's controls on the built-in (UA) look: each tab shows a
// group of widgets, and the app reacts to their events.

STYLE :: #load("widgets.css", string)

SIZES := []string{"Small", "Medium", "Large"}

Msg :: enum {
	Ask_Reset, // opens the confirmation dialog
	Reset,
	Cancel,
}

App :: struct {
	volume:       sk.Node,
	volume_value: sk.Node,
	size:         sk.Node,
	summary:      sk.Node,
	confirm:      sk.Node,
}

main :: proc() {
	ui := sk.create({title = "Widgets", size = {520, 420}})
	sk.add_stylesheet(ui, "widgets.css", STYLE)

	sk.mount(ui, sk.col(id = "root", children = {
		sk.tabs({"Controls", "List", "About"}, {
			sk.col(id = "controls", children = {
				sk.row(class = "field", children = {
					sk.text("Volume", id = "volume-label", class = "label"),
					sk.slider(40, id = "volume"),
					sk.text("40", id = "volume-value"),
				}),
				sk.row(class = "field", children = {
					sk.text("Size", id = "size-label", class = "label"),
					sk.radio_group(SIZES, selected = 1, id = "size"),
				}),
				sk.text("Medium, volume 40", id = "summary"),
				sk.row(children = {sk.button("Reset…", Msg.Ask_Reset, id = "reset", tooltip = "Put the volume and size back")}),
			}),
			// 10,000 rows; only those in view exist as nodes (Fill events).
			sk.list(10_000, 32, id = "rows"),
			sk.col(id = "about", children = {
				sk.text("Every control here is a node: agents see it in `tree` and drive it with commands.", class = "note"),
			}),
		}, id = "tabs"),
	}))
	sk.mount(ui, sk.dialog(id = "confirm", children = {
		sk.text("Reset the controls?", id = "confirm-title", class = "title"),
		sk.text("Volume goes back to 40 and size to Medium."),
		sk.row(class = "actions", children = {
			sk.button("Cancel", Msg.Cancel, id = "cancel"),
			sk.button("Reset", Msg.Reset, id = "confirm-reset", class = "primary"),
		}),
	}))
	// The slider, the radio group and the dialog are named by the text
	// beside them, for assistive technology.
	sk.set_labelled_by(ui, sk.find(ui, "volume"), sk.find(ui, "volume-label"))
	sk.set_labelled_by(ui, sk.find(ui, "size"), sk.find(ui, "size-label"))
	sk.set_labelled_by(ui, sk.find(ui, "confirm"), sk.find(ui, "confirm-title"))
	app := App {
		volume       = sk.find(ui, "volume"),
		volume_value = sk.find(ui, "volume-value"),
		size         = sk.find(ui, "size"),
		summary      = sk.find(ui, "summary"),
		confirm      = sk.find(ui, "confirm"),
	}
	sk.loop(ui, app, proc(ui: ^sk.UI, app: ^App, events: []sk.Event) {
		for ev in events {
			#partial switch ev.kind {
			case .Change:
				if ev.node == app.volume do sk.set_text(ui, app.volume_value, sk.get_text(ui, app.volume))
			case .Fill:
				if !sk.valid(ui, ev.node) do continue
				sk.add(ui, ev.node, sk.text(fmt.tprintf("Row %d", ev.index + 1)))
				sk.add(ui, ev.node, sk.text(fmt.tprintf("%d B", (ev.index * 7919) % 4096), class = "size"))
			case .Action:
				msg := sk.action(ev, Msg) or_continue
				switch msg {
				case .Ask_Reset: sk.open_dialog(ui, app.confirm)
				case .Cancel:    sk.close_dialog(ui, app.confirm)
				case .Reset:
					sk.set_slider_value(ui, app.volume, 40)
					sk.set_text(ui, app.volume_value, "40")
					sk.set_selected(ui, app.size, 1)
					sk.close_dialog(ui, app.confirm)
				}
			}
			sk.set_text(ui, app.summary, summary(ui, app))
		}
	})
}

summary :: proc(ui: ^sk.UI, app: ^App) -> string {
	return fmt.tprintf("%s, volume %s", sk.get_text(ui, app.size), sk.get_text(ui, app.volume))
}

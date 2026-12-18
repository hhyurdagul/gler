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
	Ask_Save, // opens the dialog that names a preset
	Save,
	Cancel_Save,
}

App :: struct {
	volume:       sk.Node,
	volume_value: sk.Node,
	size:         sk.Node,
	name:         sk.Node,
	summary:      sk.Node,
	saved:        sk.Node,
	confirm:      sk.Node,
	save:         sk.Node,
	preset:       sk.Node,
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
				sk.row(class = "field", children = {
					sk.text("Name", id = "name-label", class = "label"),
					sk.input(placeholder = "Your name", id = "name"),
				}),
				sk.text("Medium, volume 40", id = "summary"),
				sk.text("No preset saved", id = "saved"),
				sk.row(class = "actions", children = {
					sk.button("Reset…", Msg.Ask_Reset, id = "reset", tooltip = "Put the volume and size back"),
					sk.button("Save…", Msg.Ask_Save, id = "save-as", tooltip = "Save these settings as a preset"),
				}),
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
	// Enter in the preset's name saves it, as the Save button does.
	sk.mount(ui, sk.dialog(id = "save", children = {
		sk.text("Save these settings", id = "save-title", class = "title"),
		sk.input(placeholder = "Preset name", id = "preset", label = "Preset name"),
		sk.row(class = "actions", children = {
			sk.button("Cancel", Msg.Cancel_Save, id = "save-cancel"),
			sk.button("Save", Msg.Save, id = "save-ok", class = "primary"),
		}),
	}))
	// The slider, the radio group, the name field and the dialogs are named by the text
	// beside them, for assistive technology.
	sk.set_labelled_by(ui, sk.find(ui, "volume"), sk.find(ui, "volume-label"))
	sk.set_labelled_by(ui, sk.find(ui, "size"), sk.find(ui, "size-label"))
	sk.set_labelled_by(ui, sk.find(ui, "name"), sk.find(ui, "name-label"))
	sk.set_labelled_by(ui, sk.find(ui, "confirm"), sk.find(ui, "confirm-title"))
	sk.set_labelled_by(ui, sk.find(ui, "save"), sk.find(ui, "save-title"))
	app := App {
		volume       = sk.find(ui, "volume"),
		volume_value = sk.find(ui, "volume-value"),
		size         = sk.find(ui, "size"),
		name         = sk.find(ui, "name"),
		summary      = sk.find(ui, "summary"),
		saved        = sk.find(ui, "saved"),
		confirm      = sk.find(ui, "confirm"),
		save         = sk.find(ui, "save"),
		preset       = sk.find(ui, "preset"),
	}
	sk.loop(ui, app, proc(ui: ^sk.UI, app: ^App, events: []sk.Event) {
		for ev in events {
			#partial switch ev.kind {
			case .Change:
				if ev.node == app.volume do sk.set_text(ui, app.volume_value, sk.get_text(ui, app.volume))
			case .Submit:
				if ev.node == app.preset do save_preset(ui, app)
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
				case .Ask_Save:
					sk.set_text(ui, app.preset, "")
					sk.open_dialog(ui, app.save)
				case .Save:        save_preset(ui, app)
				case .Cancel_Save: sk.close_dialog(ui, app.save)
				}
			}
			sk.set_text(ui, app.summary, summary(ui, app))
		}
	})
}

// "Medium, volume 40", after the name when one is typed.
summary :: proc(ui: ^sk.UI, app: ^App) -> string {
	settings := fmt.tprintf("%s, volume %s", sk.get_text(ui, app.size), sk.get_text(ui, app.volume))
	if name := sk.get_text(ui, app.name); name != "" do return fmt.tprintf("%s: %s", name, settings)
	return settings
}

// Saves the settings under the preset field's name and closes its dialog.
save_preset :: proc(ui: ^sk.UI, app: ^App) {
	name := sk.get_text(ui, app.preset)
	sk.set_text(ui, app.saved, fmt.tprintf("Saved as “%s”", name if name != "" else "Untitled"))
	sk.close_dialog(ui, app.save)
}

package widgets

import "core:fmt"
import sk "../../skald"

// A gallery of Skald's controls on the built-in (UA) look: each tab shows a
// group of widgets, and the app reacts to their events. The "…" button opens
// a menu of actions (with a submenu), the "Share" button a popover; Shift+F10
// (the keyboard's context-menu key) opens the same menu as a context menu at
// the focused control.

STYLE :: #load("widgets.css", string)

SIZES := []string{"Small", "Medium", "Large"}

Msg :: enum {
	Ask_Reset, // opens the confirmation dialog
	Reset,
	Cancel,
	Ask_Save, // opens the dialog that names a preset
	Save,
	Cancel_Save,
	More,      // opens the actions menu under the "…" button
	Pick_Size, // a size from the menu's submenu (data: its index)
	Share,     // opens the share popover
	Share_Done,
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
	more:         sk.Node,
	actions:      sk.Node,
	share:        sk.Node,
	share_pop:    sk.Node,
}

main :: proc() {
	ui := sk.create({title = "Widgets", size = {520, 420}})
	sk.add_stylesheet(ui, "widgets.css", STYLE)

	// `ref`s fill in the app's handles as the tree is built; the slider, the
	// radio group, the name field and the dialogs are named by the text
	// beside them (`labelled_by`), for assistive technology.
	app: App
	sk.mount(ui, sk.col(id = "root", children = {
		sk.tabs({"Controls", "List", "About"}, {
			sk.col(id = "controls", children = {
				sk.row(class = "field", children = {
					sk.text("Volume", id = "volume-label", class = "label"),
					sk.slider(40, id = "volume", labelled_by = "volume-label", ref = &app.volume),
					sk.text("40", id = "volume-value", ref = &app.volume_value),
				}),
				sk.row(class = "field", children = {
					sk.text("Size", id = "size-label", class = "label"),
					sk.radio_group(SIZES, selected = 1, id = "size", labelled_by = "size-label", ref = &app.size),
				}),
				sk.row(class = "field", children = {
					sk.text("Name", id = "name-label", class = "label"),
					sk.input(placeholder = "Your name", id = "name", labelled_by = "name-label", ref = &app.name),
				}),
				sk.text("Medium, volume 40", id = "summary", ref = &app.summary),
				sk.text("No preset saved", id = "saved", ref = &app.saved),
				sk.row(class = "actions", children = {
					sk.button("Reset…", Msg.Ask_Reset, id = "reset", tooltip = "Put the volume and size back"),
					sk.button("Save…", Msg.Ask_Save, id = "save-as", tooltip = "Save these settings as a preset"),
					sk.button("Share", Msg.Share, id = "share", tooltip = "Share these settings", ref = &app.share),
					sk.button("…", Msg.More, id = "more", tooltip = "More actions", ref = &app.more),
				}),
			}),
			// 10,000 rows; only those in view exist as nodes (Fill events).
			sk.list(10_000, 32, id = "rows"),
			sk.col(id = "about", children = {
				sk.text("Every control here is a node: agents see it in `tree` and drive it with commands.", class = "note"),
			}),
		}, id = "tabs"),
	}))
	sk.mount(ui, sk.dialog(id = "confirm", labelled_by = "confirm-title", ref = &app.confirm, children = {
		sk.text("Reset the controls?", id = "confirm-title", class = "title"),
		sk.text("Volume goes back to 40 and size to Medium."),
		sk.row(class = "actions", children = {
			sk.button("Cancel", Msg.Cancel, id = "cancel"),
			sk.button("Reset", Msg.Reset, id = "confirm-reset", class = "primary"),
		}),
	}))
	// The actions menu: opened under "…", or at the focused control with
	// Shift+F10 (where a right click would open a context menu).
	sk.mount(ui, sk.menu(id = "actions", label = "Actions", ref = &app.actions, items = {
		sk.menu_item("Reset…", Msg.Ask_Reset, id = "menu-reset"),
		sk.menu_item("Save as preset…", Msg.Ask_Save, id = "menu-save"),
		sk.separator(),
		sk.submenu("Size", id = "menu-size", items = {
			sk.menu_item("Small", Msg.Pick_Size, data = 0),
			sk.menu_item("Medium", Msg.Pick_Size, data = 1),
			sk.menu_item("Large", Msg.Pick_Size, data = 2),
		}),
		sk.separator(),
		sk.menu_item("Delete preset", Msg.Cancel, id = "menu-delete", disabled = true),
	}))
	// A popover: content anchored under the Share button, not modal.
	sk.mount(ui, sk.popover(id = "share-pop", labelled_by = "share-title", ref = &app.share_pop, children = {
		sk.text("Share these settings", id = "share-title", class = "title"),
		sk.checkbox("Include my name", true, id = "share-name"),
		sk.row(class = "actions", children = {sk.button("Done", Msg.Share_Done, id = "share-done", class = "primary")}),
	}))
	// Enter in the preset's name saves it, as the Save button does.
	sk.mount(ui, sk.dialog(id = "save", labelled_by = "save-title", ref = &app.save, children = {
		sk.text("Save these settings", id = "save-title", class = "title"),
		sk.input(placeholder = "Preset name", id = "preset", label = "Preset name", ref = &app.preset),
		sk.row(class = "actions", children = {
			sk.button("Cancel", Msg.Cancel_Save, id = "save-cancel"),
			sk.button("Save", Msg.Save, id = "save-ok", class = "primary"),
		}),
	}))
	sk.loop(ui, app, proc(ui: ^sk.UI, app: ^App, events: []sk.Event) {
		for ev in events {
			#partial switch ev.kind {
			case .Change:
				if ev.node == app.volume do sk.set_text(ui, app.volume_value, sk.get_text(ui, app.volume))
			case .Submit:
				if ev.node == app.preset do save_preset(ui, app)
			case .Key:
				// Shift+F10: the actions as a context menu, at the bottom left
				// of the focused control (or the window's top left).
				if sk.is_key(ev, .F10, {.Shift}) {
					at := [2]f32{20, 20}
					if f, ok := sk.focused(ui); ok {
						r := sk.rect(ui, f)
						at = {r.x, r.y + r.h}
					}
					sk.open_popover_at(ui, app.actions, at)
				}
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
				// The button that opened a popover closes it again (a press
				// on it does not dismiss it).
				case .More:
					if sk.popover_open(ui, app.actions) {
						sk.close_popover(ui, app.actions)
					} else {
						sk.open_popover(ui, app.actions, app.more)
					}
				case .Pick_Size: sk.set_selected(ui, app.size, ev.action.data)
				case .Share:
					if sk.popover_open(ui, app.share_pop) {
						sk.close_popover(ui, app.share_pop)
					} else {
						sk.open_popover(ui, app.share_pop, app.share)
					}
				case .Share_Done: sk.close_popover(ui, app.share_pop)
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

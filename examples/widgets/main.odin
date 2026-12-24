package widgets

import "core:fmt"
import sk "../../skald"
import _ "../../skald/formats/svg"

// A gallery of Skald's controls on the built-in (UA) look: each tab shows a
// group of widgets, and the app reacts to their events. The "…" button opens
// a menu of actions (with a submenu), the "Share" button a popover; a right
// click, the Menu key or Shift+F10 opens the same menu as a context menu
// (the Context_Menu event says where). The Editor tab holds an editable
// paragraph of styled spans: the B, I and Link buttons (or Ctrl+B, Ctrl+I)
// style its selection, and the text under it follows its edits. The About
// tab shows a canvas the app draws the volume into whenever it changes, and
// an SVG icon (skald/formats/svg, imported for it) at two sizes, drawn
// sharp at each in its node's CSS color; the meter can be dragged into another
// program as a picture.

STYLE :: #load("widgets.css", string)

// The About tab's icon: a quill in currentColor.
QUILL :: #load("quill.svg")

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
	Bold,      // the editor's toolbar: style its selection
	Italic,
	Link,
	Open_Link, // a link in the editor (its data: which)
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
	meter:        sk.Canvas,
	doc:          sk.Node,
	doc_text:     sk.Node,
}

// The volume meter's canvas: twice the px of its 240 × 60 box, so it stays
// sharp on a 2x screen (and is drawn smoothly smaller on a 1x one).
METER_SIZE :: [2]int{480, 120}

// A speaker with its sound waves, in a 16-unit box (SVG path data).
SPEAKER :: "M1 5.5h3l4-3.5v12l-4-3.5H1z M10 5.6A3.2 3.2 0 0 1 10 10.4L9.1 9.5A2 2 0 0 0 9.1 6.5Z M11.6 3.4A6 6 0 0 1 11.6 12.6L10.7 11.7A4.7 4.7 0 0 0 10.7 4.3Z"

main :: proc() {
	ui := sk.create({title = "Widgets", size = {520, 420}})
	sk.add_stylesheet(ui, "widgets.css", STYLE)

	// `ref`s fill in the app's handles as the tree is built; the slider, the
	// radio group, the name field and the dialogs are named by the text
	// beside them (`labelled_by`), for assistive technology.
	app: App
	if err := sk.add_image(ui, "quill", QUILL); err != "" do fmt.eprintln("widgets: quill.svg:", err)
	app.meter, _ = sk.add_canvas(ui, "meter", METER_SIZE.x, METER_SIZE.y)
	draw_meter(app.meter, 40)
	sk.mount(ui, sk.col(id = "root", role = .Main, children = {
		sk.tabs({"Controls", "List", "Editor", "About"}, {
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
			sk.col(id = "editor", children = {
				sk.row(class = "actions", children = {
					sk.button("B", Msg.Bold, id = "bold", label = "Bold", tooltip = "Bold (Ctrl+B)"),
					sk.button("I", Msg.Italic, id = "italic", label = "Italic", tooltip = "Italic (Ctrl+I)"),
					sk.button("Link", Msg.Link, id = "link", tooltip = "Make the selection a link"),
				}),
				sk.para(id = "doc", editable = true, ref = &app.doc, children = {
					sk.span("Rich text: "),
					sk.span("bold", class = "b"),
					sk.span(", "),
					sk.span("italic", class = "i"),
					sk.span(" and "),
					sk.link("links", Msg.Open_Link),
					sk.span(", edited in place."),
				}),
				sk.text("", id = "doc-text", ref = &app.doc_text),
			}),
			sk.col(id = "about", children = {
				sk.row(id = "icons", children = {
					sk.image("quill", id = "quill", label = "Skald"),
					sk.image("quill", id = "quill-small", label = "Skald, small"),
				}),
				sk.text("Every control here is a node: agents see it in `tree` and drive it with commands.", class = "note"),
				sk.canvas("meter", id = "meter", label = "Volume"),
			}),
		}, id = "tabs"),
	}))
	sk.mount(ui, sk.dialog(id = "confirm", labelled_by = "confirm-title", ref = &app.confirm, children = {
		sk.heading("Reset the controls?", 2, id = "confirm-title", class = "title"),
		sk.text("Volume goes back to 40 and size to Medium."),
		sk.row(class = "actions", children = {
			sk.button("Cancel", Msg.Cancel, id = "cancel"),
			sk.button("Reset", Msg.Reset, id = "confirm-reset", class = "primary"),
		}),
	}))
	sk.set_draggable(ui, sk.find(ui, "meter"), true)
	// The actions menu: opened under "…", or as a context menu where the app
	// is asked for one (a right click, the Menu key, Shift+F10).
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
		sk.heading("Share these settings", 2, id = "share-title", class = "title"),
		sk.checkbox("Include my name", true, id = "share-name"),
		sk.row(class = "actions", children = {sk.button("Done", Msg.Share_Done, id = "share-done", class = "primary")}),
	}))
	// Enter in the preset's name saves it, as the Save button does.
	sk.mount(ui, sk.dialog(id = "save", labelled_by = "save-title", ref = &app.save, children = {
		sk.heading("Save these settings", 2, id = "save-title", class = "title"),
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
				if ev.node == app.volume {
					sk.set_text(ui, app.volume_value, sk.get_text(ui, app.volume))
					draw_meter(app.meter, sk.slider_value(ui, app.volume))
				}
				if ev.node == app.doc do sk.set_text(ui, app.doc_text, fmt.tprintf("%d characters", len(sk.rich_text(ui, app.doc))))
			case .Key:
				// The editor's shortcuts (keys it does not use reach the app).
				if ev.node == app.doc && ev.mods == {sk.PRIMARY_MOD} {
					#partial switch ev.key {
					case .B: toggle_class(ui, app.doc, "b")
					case .I: toggle_class(ui, app.doc, "i")
					}
				}
			case .Drag_Start:
				if err := sk.start_drag(ui, image = "meter"); err != "" do fmt.eprintln("widgets: dragging:", err)
			case .Submit:
				if ev.node == app.preset do save_preset(ui, app)
			case .Context_Menu:
				// The actions as a context menu: where the right button went
				// down, or from the keyboard at the middle of the focused
				// control (or of the window).
				sk.open_popover_at(ui, app.actions, ev.pos)
			case .Fill:
				if !sk.is_valid(ui, ev.node) do continue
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
					draw_meter(app.meter, 40)
					sk.set_selected_index(ui, app.size, 1)
					sk.close_dialog(ui, app.confirm)
					sk.announce(ui, "Controls reset") // nothing on the screen says it
				case .Ask_Save:
					sk.set_text(ui, app.preset, "")
					sk.open_dialog(ui, app.save)
				case .Save:        save_preset(ui, app)
				case .Cancel_Save: sk.close_dialog(ui, app.save)
				// The button that opened a popover closes it again (a press
				// on it does not dismiss it).
				case .More:
					if sk.is_popover_open(ui, app.actions) {
						sk.close_popover(ui, app.actions)
					} else {
						sk.open_popover(ui, app.actions, app.more)
					}
				case .Pick_Size: sk.set_selected_index(ui, app.size, ev.action.data)
				case .Share:
					if sk.is_popover_open(ui, app.share_pop) {
						sk.close_popover(ui, app.share_pop)
					} else {
						sk.open_popover(ui, app.share_pop, app.share)
					}
				case .Share_Done: sk.close_popover(ui, app.share_pop)
				// The toolbar took focus from the paragraph, whose selection
				// stays: style it, and give focus back.
				case .Bold:
					toggle_class(ui, app.doc, "b")
					sk.focus(ui, app.doc)
				case .Italic:
					toggle_class(ui, app.doc, "i")
					sk.focus(ui, app.doc)
				case .Link:
					anchor, caret := sk.selection(ui, app.doc)
					sk.rich_set_link(ui, app.doc, min(caret, anchor), max(caret, anchor), Msg.Open_Link)
					sk.focus(ui, app.doc)
				case .Open_Link:
				}
			}
			sk.set_text(ui, app.summary, summary(ui, app))
		}
	})
}

// Draws the volume (0 to 100) into the meter's canvas: a speaker, and a
// track filled to the volume with a tick every 10.
draw_meter :: proc(c: sk.Canvas, volume: f64) {
	blue :: sk.Color{0x2f, 0x6f, 0xed, 255}
	sk.canvas_clear(c)
	sk.canvas_rect(c, {0, 0, f32(METER_SIZE.x), f32(METER_SIZE.y)}, {0xee, 0xf1, 0xf6, 255}, radius = 24)
	_ = sk.canvas_path(c, SPEAKER, blue, at = {20, 12}, scale = 6)
	track := sk.Rect{140, 52, 310, 16}
	for k in 0 ..= 10 {
		x := track.x + track.w * f32(k) / 10
		sk.canvas_line(c, {x, 28}, {x, 40}, {0x9a, 0xa0, 0xab, 255}, 3)
	}
	sk.canvas_rect(c, track, {0xc9, 0xcc, 0xd3, 255}, radius = 8)
	sk.canvas_rect(c, {track.x, track.y, track.w * f32(volume) / 100, track.h}, blue, radius = 8)
}

// Bold or italic on the editor's selection, or off when all of it has it (at
// a caret: what typing there takes next).
toggle_class :: proc(ui: ^sk.UI, doc: sk.Node, class: string) {
	anchor, caret := sk.selection(ui, doc)
	lo, hi := min(caret, anchor), max(caret, anchor)
	sk.rich_set_class(ui, doc, lo, hi, class, !sk.rich_has_class(ui, doc, lo, hi, class))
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

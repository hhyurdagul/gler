package widgets

import "core:fmt"
import "../../gler"
import _ "../../gler/formats/svg"

// A gallery of Gler's controls on the built-in (UA) look: each tab shows a
// group of widgets, and the app reacts to their events. The "…" button opens
// a menu of actions (with a submenu), the "Share" button a popover; a right
// click, the Menu key or Shift+F10 opens the same menu as a context menu
// (the Context_Menu event says where). The Editor tab holds an editable
// paragraph of styled spans: the B, I and Link buttons (or Ctrl+B, Ctrl+I)
// style its selection, and the text under it follows its edits. The About
// tab shows a canvas the app draws the volume into whenever it changes, and
// an SVG icon (gler/formats/svg, imported for it) at two sizes, drawn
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
	volume:       gler.Node,
	volume_value: gler.Node,
	size:         gler.Node,
	name:         gler.Node,
	summary:      gler.Node,
	saved:        gler.Node,
	confirm:      gler.Node,
	save:         gler.Node,
	preset:       gler.Node,
	more:         gler.Node,
	actions:      gler.Node,
	share:        gler.Node,
	share_pop:    gler.Node,
	meter:        gler.Canvas,
	doc:          gler.Node,
	doc_text:     gler.Node,
}

// The volume meter's canvas: twice the px of its 240 × 60 box, so it stays
// sharp on a 2x screen (and is drawn smoothly smaller on a 1x one).
METER_SIZE :: [2]int{480, 120}

// A speaker with its sound waves, in a 16-unit box (SVG path data).
SPEAKER :: "M1 5.5h3l4-3.5v12l-4-3.5H1z M10 5.6A3.2 3.2 0 0 1 10 10.4L9.1 9.5A2 2 0 0 0 9.1 6.5Z M11.6 3.4A6 6 0 0 1 11.6 12.6L10.7 11.7A4.7 4.7 0 0 0 10.7 4.3Z"

main :: proc() {
	ui := gler.create({title = "Widgets", size = {520, 420}})
	gler.add_stylesheet(ui, "widgets.css", STYLE)

	// `ref`s fill in the app's handles as the tree is built; the slider, the
	// radio group, the name field and the dialogs are named by the text
	// beside them (`labelled_by`), for assistive technology.
	app: App
	if err := gler.add_image(ui, "quill", QUILL); err != "" do fmt.eprintln("widgets: quill.svg:", err)
	app.meter, _ = gler.add_canvas(ui, "meter", METER_SIZE.x, METER_SIZE.y)
	draw_meter(app.meter, 40)
	gler.mount(ui, gler.col(id = "root", role = .Main, children = {
		gler.tabs({"Controls", "List", "Editor", "About"}, {
			gler.col(id = "controls", children = {
				gler.row(class = "field", children = {
					gler.text("Volume", id = "volume-label", class = "label"),
					gler.slider(40, id = "volume", labelled_by = "volume-label", ref = &app.volume),
					gler.text("40", id = "volume-value", ref = &app.volume_value),
				}),
				gler.row(class = "field", children = {
					gler.text("Size", id = "size-label", class = "label"),
					gler.radio_group(SIZES, selected = 1, id = "size", labelled_by = "size-label", ref = &app.size),
				}),
				gler.row(class = "field", children = {
					gler.text("Name", id = "name-label", class = "label"),
					gler.input(placeholder = "Your name", id = "name", labelled_by = "name-label", ref = &app.name),
				}),
				gler.text("Medium, volume 40", id = "summary", ref = &app.summary),
				gler.text("No preset saved", id = "saved", ref = &app.saved),
				gler.row(class = "actions", children = {
					gler.button("Reset…", Msg.Ask_Reset, id = "reset", tooltip = "Put the volume and size back"),
					gler.button("Save…", Msg.Ask_Save, id = "save-as", tooltip = "Save these settings as a preset"),
					gler.button("Share", Msg.Share, id = "share", tooltip = "Share these settings", ref = &app.share),
					gler.button("…", Msg.More, id = "more", tooltip = "More actions", ref = &app.more),
				}),
			}),
			// 10,000 rows; only those in view exist as nodes (Fill events).
			gler.list(10_000, 32, id = "rows"),
			gler.col(id = "editor", children = {
				gler.row(class = "actions", children = {
					gler.button("B", Msg.Bold, id = "bold", label = "Bold", tooltip = "Bold (Ctrl+B)"),
					gler.button("I", Msg.Italic, id = "italic", label = "Italic", tooltip = "Italic (Ctrl+I)"),
					gler.button("Link", Msg.Link, id = "link", tooltip = "Make the selection a link"),
				}),
				gler.para(id = "doc", editable = true, ref = &app.doc, children = {
					gler.span("Rich text: "),
					gler.span("bold", class = "b"),
					gler.span(", "),
					gler.span("italic", class = "i"),
					gler.span(" and "),
					gler.link("links", Msg.Open_Link),
					gler.span(", edited in place."),
				}),
				gler.text("", id = "doc-text", ref = &app.doc_text),
			}),
			gler.col(id = "about", children = {
				gler.row(id = "icons", children = {
					gler.image("quill", id = "quill", label = "Gler"),
					gler.image("quill", id = "quill-small", label = "Gler, small"),
				}),
				gler.text("Every control here is a node: agents see it in `tree` and drive it with commands.", class = "note"),
				gler.canvas("meter", id = "meter", label = "Volume"),
			}),
		}, id = "tabs"),
	}))
	gler.mount(ui, gler.dialog(id = "confirm", labelled_by = "confirm-title", ref = &app.confirm, children = {
		gler.heading("Reset the controls?", 2, id = "confirm-title", class = "title"),
		gler.text("Volume goes back to 40 and size to Medium."),
		gler.row(class = "actions", children = {
			gler.button("Cancel", Msg.Cancel, id = "cancel"),
			gler.button("Reset", Msg.Reset, id = "confirm-reset", class = "primary"),
		}),
	}))
	gler.set_draggable(ui, gler.find(ui, "meter"), true)
	// The actions menu: opened under "…", or as a context menu where the app
	// is asked for one (a right click, the Menu key, Shift+F10).
	gler.mount(ui, gler.menu(id = "actions", label = "Actions", ref = &app.actions, items = {
		gler.menu_item("Reset…", Msg.Ask_Reset, id = "menu-reset"),
		gler.menu_item("Save as preset…", Msg.Ask_Save, id = "menu-save"),
		gler.separator(),
		gler.submenu("Size", id = "menu-size", items = {
			gler.menu_item("Small", Msg.Pick_Size, data = 0),
			gler.menu_item("Medium", Msg.Pick_Size, data = 1),
			gler.menu_item("Large", Msg.Pick_Size, data = 2),
		}),
		gler.separator(),
		gler.menu_item("Delete preset", Msg.Cancel, id = "menu-delete", disabled = true),
	}))
	// A popover: content anchored under the Share button, not modal.
	gler.mount(ui, gler.popover(id = "share-pop", labelled_by = "share-title", ref = &app.share_pop, children = {
		gler.heading("Share these settings", 2, id = "share-title", class = "title"),
		gler.checkbox("Include my name", true, id = "share-name"),
		gler.row(class = "actions", children = {gler.button("Done", Msg.Share_Done, id = "share-done", class = "primary")}),
	}))
	// Enter in the preset's name saves it, as the Save button does.
	gler.mount(ui, gler.dialog(id = "save", labelled_by = "save-title", ref = &app.save, children = {
		gler.heading("Save these settings", 2, id = "save-title", class = "title"),
		gler.input(placeholder = "Preset name", id = "preset", label = "Preset name", ref = &app.preset),
		gler.row(class = "actions", children = {
			gler.button("Cancel", Msg.Cancel_Save, id = "save-cancel"),
			gler.button("Save", Msg.Save, id = "save-ok", class = "primary"),
		}),
	}))
	gler.loop(ui, app, proc(ui: ^gler.UI, app: ^App, events: []gler.Event) {
		for ev in events {
			#partial switch ev.kind {
			case .Change:
				if ev.node == app.volume {
					gler.set_text(ui, app.volume_value, gler.get_text(ui, app.volume))
					draw_meter(app.meter, gler.slider_value(ui, app.volume))
				}
				if ev.node == app.doc do gler.set_text(ui, app.doc_text, fmt.tprintf("%d characters", len(gler.rich_text(ui, app.doc))))
			case .Key:
				// The editor's shortcuts (keys it does not use reach the app).
				if ev.node == app.doc && ev.mods == {gler.PRIMARY_MOD} {
					#partial switch ev.key {
					case .B: toggle_class(ui, app.doc, "b")
					case .I: toggle_class(ui, app.doc, "i")
					}
				}
			case .Drag_Start:
				if err := gler.start_drag(ui, image = "meter"); err != "" do fmt.eprintln("widgets: dragging:", err)
			case .Submit:
				if ev.node == app.preset do save_preset(ui, app)
			case .Context_Menu:
				// The actions as a context menu: where the right button went
				// down, or from the keyboard at the middle of the focused
				// control (or of the window).
				gler.open_popover_at(ui, app.actions, ev.pos)
			case .Fill:
				if !gler.is_valid(ui, ev.node) do continue
				gler.add(ui, ev.node, gler.text(fmt.tprintf("Row %d", ev.index + 1)))
				gler.add(ui, ev.node, gler.text(fmt.tprintf("%d B", (ev.index * 7919) % 4096), class = "size"))
			case .Action:
				msg := gler.action(ev, Msg) or_continue
				switch msg {
				case .Ask_Reset: gler.open_dialog(ui, app.confirm)
				case .Cancel:    gler.close_dialog(ui, app.confirm)
				case .Reset:
					gler.set_slider_value(ui, app.volume, 40)
					gler.set_text(ui, app.volume_value, "40")
					draw_meter(app.meter, 40)
					gler.set_selected_index(ui, app.size, 1)
					gler.close_dialog(ui, app.confirm)
					gler.announce(ui, "Controls reset") // nothing on the screen says it
				case .Ask_Save:
					gler.set_text(ui, app.preset, "")
					gler.open_dialog(ui, app.save)
				case .Save:        save_preset(ui, app)
				case .Cancel_Save: gler.close_dialog(ui, app.save)
				// The button that opened a popover closes it again (a press
				// on it does not dismiss it).
				case .More:
					if gler.is_popover_open(ui, app.actions) {
						gler.close_popover(ui, app.actions)
					} else {
						gler.open_popover(ui, app.actions, app.more)
					}
				case .Pick_Size: gler.set_selected_index(ui, app.size, ev.action.data)
				case .Share:
					if gler.is_popover_open(ui, app.share_pop) {
						gler.close_popover(ui, app.share_pop)
					} else {
						gler.open_popover(ui, app.share_pop, app.share)
					}
				case .Share_Done: gler.close_popover(ui, app.share_pop)
				// The toolbar took focus from the paragraph, whose selection
				// stays: style it, and give focus back.
				case .Bold:
					toggle_class(ui, app.doc, "b")
					gler.focus(ui, app.doc)
				case .Italic:
					toggle_class(ui, app.doc, "i")
					gler.focus(ui, app.doc)
				case .Link:
					anchor, caret := gler.selection(ui, app.doc)
					gler.rich_set_link(ui, app.doc, min(caret, anchor), max(caret, anchor), Msg.Open_Link)
					gler.focus(ui, app.doc)
				case .Open_Link:
				}
			}
			gler.set_text(ui, app.summary, summary(ui, app))
		}
	})
}

// Draws the volume (0 to 100) into the meter's canvas: a speaker, and a
// track filled to the volume with a tick every 10.
draw_meter :: proc(c: gler.Canvas, volume: f64) {
	blue :: gler.Color{0x2f, 0x6f, 0xed, 255}
	gler.canvas_clear(c)
	gler.canvas_rect(c, {0, 0, f32(METER_SIZE.x), f32(METER_SIZE.y)}, {0xee, 0xf1, 0xf6, 255}, radius = 24)
	_ = gler.canvas_path(c, SPEAKER, blue, at = {20, 12}, scale = 6)
	track := gler.Rect{140, 52, 310, 16}
	for k in 0 ..= 10 {
		x := track.x + track.w * f32(k) / 10
		gler.canvas_line(c, {x, 28}, {x, 40}, {0x9a, 0xa0, 0xab, 255}, 3)
	}
	gler.canvas_rect(c, track, {0xc9, 0xcc, 0xd3, 255}, radius = 8)
	gler.canvas_rect(c, {track.x, track.y, track.w * f32(volume) / 100, track.h}, blue, radius = 8)
}

// Bold or italic on the editor's selection, or off when all of it has it (at
// a caret: what typing there takes next).
toggle_class :: proc(ui: ^gler.UI, doc: gler.Node, class: string) {
	anchor, caret := gler.selection(ui, doc)
	lo, hi := min(caret, anchor), max(caret, anchor)
	gler.rich_set_class(ui, doc, lo, hi, class, !gler.rich_has_class(ui, doc, lo, hi, class))
}

// "Medium, volume 40", after the name when one is typed.
summary :: proc(ui: ^gler.UI, app: ^App) -> string {
	settings := fmt.tprintf("%s, volume %s", gler.get_text(ui, app.size), gler.get_text(ui, app.volume))
	if name := gler.get_text(ui, app.name); name != "" do return fmt.tprintf("%s: %s", name, settings)
	return settings
}

// Saves the settings under the preset field's name and closes its dialog.
save_preset :: proc(ui: ^gler.UI, app: ^App) {
	name := gler.get_text(ui, app.preset)
	gler.set_text(ui, app.saved, fmt.tprintf("Saved as “%s”", name if name != "" else "Untitled"))
	gler.close_dialog(ui, app.save)
}

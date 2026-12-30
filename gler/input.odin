package gler

import "base:intrinsics"
import "core:fmt"
import raster "raster"

Event_Kind :: enum u8 {
	Action, // a button with an action was clicked (or pressed with Enter/Space), a timer fired (`every`, `after`), a thread reported (`post`)
	Key,    // a key press nothing in the UI used: `key`, `mods`, `char`, `repeat`; `node` is the focused node or the root
	Change, // the user changed a control's value; read it with `get_text`, `rich_text` (an editable para), `is_checked`, `selected_index` or `slider_value`
	Submit, // Enter in an input or an editable para, Primary+Enter in a textarea
	Close,  // the user closed a dialog (Escape), or a popover or menu (Escape, a press outside it, focus leaving it); `node` is it
	Fill,   // a virtual list built row `index`: `node` is the empty row (a recycling list's may hold the content of the row it took over: update it), add its content (stale if the app's own calls earlier in the same batch removed the row: check `is_valid`)
	Focus,  // `node` took keyboard focus (a press, Tab, `focus`, assistive technology)
	Blur,   // `node` lost keyboard focus (before the Focus event of the node that took it, if any)
	Double_Click, // the left button pressed twice in a row at one place and released on `node` (after the second click's own events); `pos`, `mods`
	Context_Menu, // the right button pressed on `node`, or the Menu key or Shift+F10 (`node`: the focused node, else the root); `pos`: where to show a menu, `mods`. On a field Gler's own opens when the app opens none (`refuse_edit_menu`)
	Aux_Click,    // the middle, back or forward `button` pressed and released on `node`; `pos`, `mods`
	Drag_Start, // the user began to drag `node` (set_draggable) from `pos`: answer with `start_drag`
	Drag_End,   // what `start_drag` began is over: `dropped` says whether something took it
	Drop,   // files or text dropped on `node` at `pos`: `files`, `text` (text on a field goes into it, but several lines on an editable paragraph of a document: set_document_part)
	Paste_Image, // the user pasted (Primary+V) an image, and no text: `clipboard_image` has it; `node` is the focused node or the root. (Pasted text goes into the focused field; with none it is a Key event)
	Transition_End, // a CSS transition of `node` ran to its end (`prop`): raised once per property when the end value shows, not for one that was cancelled (the value changed again, an animation took the property, `display: none`, the node was removed) or for a pseudo-element's
	Animation_Iteration, // a CSS animation of `node` (`text`: its @keyframes name) began another iteration after the first, `index` (1 for the second); one event per update, with the latest, when several passed at once
	Animation_End, // a CSS animation of `node` (`text`: its @keyframes name) ran through its last iteration: not for an endless one, a paused one, one that was removed or hidden (`display: none`), and not again while it stays ended
	// A node that tracks the pointer (set_track_pointer) reports its left
	// button's presses as these instead of clicking: `pos` the window point,
	// `local` the point in its border box (through its transforms). After the
	// press it captures the pointer: the moves and the release go to it until
	// the release, wherever they are (outside it, outside the window).
	Pointer_Down,   // the left button (or one finger) went down on `node`; `mods`, `index`: the clicks in a row (2: a double click)
	Pointer_Move,   // the pointer moved while `node` holds it (no event for moves without a press)
	Pointer_Up,     // the button was released: `node` lets the pointer go; `mods`
	Pointer_Cancel, // `node` lost the pointer without a release (the platform took it, the window lost focus, `node` was removed, disabled or stopped tracking, a dialog opened): `node` may be stale (check `is_valid`), `pos` the last point reported
	Scroll, // `node` (set_track_scroll) shows another part of its content: `scroll_offset`
	Zoom, // the user zoomed `node` (set_zoomable) by `zoom` about `pos`: a pinch, or the wheel with Primary held
	// Of a document, fields that the app edits as one (set_document_part); `node` is the part the
	// selection began in.
	Select,  // the text that is selected in it is other text now, or none: over several parts (`document_selection`) or within one, `node` (`selection`); `node` may be stale (check `is_valid`)
	Replace, // the user typed over such a selection: `text` ("": an input method begins to compose there) is to take the place of `selection` (a part that is read-only may be in it), and the caret to go after it
	// About the window (`node`: the root).
	Window_Focus,  // it took the keyboard's focus, when it opens too: the time to look again at what other programs may have changed
	Window_Blur,   // ...another window has it now
	Close_Request, // the user asked to close it (its close button, the system's; in a browser, the page is about to go). It closes once the app handled this event, unless the app calls `refuse_close` meanwhile
}

// Where an Action event comes from, besides a node's own click or key and a
// timer (`Event.timer`); why a Close_Request does (.None: the window's own
// close button).
Event_Source :: enum u8 {
	None,
	Post,    // a thread's `post`
	Widget,  // a widget's `raise`
	Command, // a command the app added (add_command); `command_args` has its arguments
	Files,   // a file dialog's answer (pick_files): `files`, `text`
	Quit,    // a Close_Request because the app is to end: the system asks it to (its Quit, a shutdown), or its main window closes
	Opener,  // a Close_Request because the window that opened this one, to which it is attached, closes
}

// The mouse buttons. Back and forward are the side buttons (X1, X2).
Mouse_Button :: enum u8 {
	Left,
	Right,
	Middle,
	Back,
	Forward,
}

@(private)
MOUSE_BUTTON_NAMES := [Mouse_Button]string {
	.Left    = "left",
	.Right   = "right",
	.Middle  = "middle",
	.Back    = "back",
	.Forward = "forward",
}

// A file dropped on the window (a Drop event). On the desktop `name` is its
// path and `data` is nil: read it when the app wants it (`read_file`). In
// a browser, which gives no paths, `name` is the file's name and `data` its
// contents (nil for a file larger than MAX_DROP_BYTES).
User_File :: struct {
	name: string,
	data: []byte,
	size: int, // bytes (-1: unknown, a path that could not be read)
}

// The largest file a browser drop hands over (its contents are copied into
// the module's memory).
MAX_DROP_BYTES :: 64 << 20

// The event's node is the one under the pointer, or the control or
// clickable box it is in: `node` of Double_Click, Context_Menu, Aux_Click and
// Drop events (event_target).
//
// The strings and slices of a Drop event (`files`, `text`) belong to the
// UI: they stay valid while the app handles the batch that holds the event
// (until the next `wait`); copy what must last longer.
Event :: struct {
	kind:   Event_Kind,
	node:   Node,
	action: Action, // Action events; Change, Submit and Drag_Start: its `data` is what the node was built with
	char:   rune,   // Key events: the character the key types, for what takes text but is no field (0: none, or with Ctrl, Alt or Super held); `key` is .None for one that has no name
	repeat: bool,   // Key events, and Action events from the keyboard: the key is held down, and this is not its first
	key:    Key,    // Key events; Action events from the keyboard: Enter or Space (.None for a click or a timer)
	command: Edit_Command, // Key events: what the key does in a field, `.None` for most; `.Cut` is Primary+X, and Shift+Delete where that cuts
	mods:   Mods,   // Key events; Action events from a click, Double_Click, Context_Menu, Aux_Click, Pointer_Down, Pointer_Up: the modifiers held
	index:  int,    // Fill events: the row's index; Animation_Iteration: the iteration begun; Pointer_Down: the clicks in a row
	timer:  Timer,  // Action events from a timer: which one (`every`/`after` return it); 0 otherwise
	button: Mouse_Button, // Aux_Click (Context_Menu: Right)
	source: Event_Source, // Action events: posted, raised by a widget, a command of the app's, a file dialog's answer; Close_Request: why
	pos:    [2]f32,       // Double_Click, Context_Menu, Aux_Click, Drag_Start, Drop, Pointer_*, Zoom: the window point (logical px)
	local:  [2]f32,       // Pointer_*, Zoom, Drag_Start: `pos` in the node's border box, from its top left corner (through its transforms; outside the box when the pointer is)
	dropped: bool,        // Drag_End: something took what was dragged
	zoom:   f32,          // Zoom: how much larger, since the last one (0.5: half the size)
	moved:  [2]f32,       // Zoom: how far the middle between two fingers on a screen came since the last one, to `pos`
	files:  []User_File, // Drop: the files dropped; a file dialog's answer: the files picked (none: cancelled)
	text:   string,         // Drop: the text dropped ("" for files); a file dialog's answer: why it could not show; Animation_Iteration, Animation_End: the animation's name (valid while the UI is)
	selection: Document_Selection, // Replace: what is to go
	prop:   Prop,           // Transition_End: the longhand that finished (`prop_name`)
}

// The contents of dropped file `f`: its `data` in a browser, else read from
// its path (allocated with `allocator`). `err` says why there are none.
read_file :: proc(f: User_File, allocator := context.allocator) -> (data: []byte, err: string) {
	if !HAS_FILES {
		if f.data == nil && f.size > 0 do return nil, fmt.tprintf("%s: %d bytes, more than the %d a browser drop hands over", f.name, f.size, MAX_DROP_BYTES)
		return clone_slice(f.data, allocator), ""
	}
	if f.data != nil do return clone_slice(f.data, allocator), ""
	return sys_read_file(f.name, allocator)
}

// A control's Change or Submit, with the `data` its constructor took.
@(private)
field_event :: proc(ui: ^UI, kind: Event_Kind, i: u32) {
	append(&ui.events, Event{kind = kind, node = handle(ui, i), action = {data = ui.nodes[i].action.data}})
}

// Decodes an action event as enum `T`: `msg := gler.action(ev, Msg) or_continue`.
action :: proc(ev: Event, $T: typeid) -> (T, bool) where intrinsics.type_is_enum(T) {
	if ev.kind != .Action || ev.action.type != T do return {}, false
	return T(ev.action.value), true
}

Click_Result :: enum u8 {
	Clicked,
	Disabled, // the click landed but the target is disabled: no event
	Hidden,   // the node has no visible box
	Covered,  // another node is on top of the node's center
}

@(private)
CLICK_RESULT_NAMES := [Click_Result]string {
	.Clicked  = "clicked",
	.Disabled = "disabled",
	.Hidden   = "hidden",
	.Covered  = "covered",
}

// The node a pointer event at node `hit` is about: the control (button,
// input, checkbox...) or clickable box it is in, else `hit` itself (0 for
// none).
@(private)
event_target :: proc(ui: ^UI, hit: u32) -> u32 {
	for n := hit; n != 0; n = ui.nodes[n].parent do if is_operable(ui, n) do return n
	return hit
}

// The node that tracks the pointer (set_track_pointer) and holds it or
// that a press at node `hit` goes to: `hit` or its nearest ancestor that
// tracks it, unless a control or clickable box comes first (a button in a
// color pad keeps its clicks). 0 for none.
@(private)
tracker_of :: proc(ui: ^UI, hit: u32) -> u32 {
	for n := hit; n != 0; n = ui.nodes[n].parent {
		if .Tracks_Pointer in ui.nodes[n].bits do return n
		if is_operable(ui, n) do return 0
	}
	return 0
}

// Reports `kind` for the node that holds the pointer, `t`, at window point `pos`.
@(private)
track_event :: proc(ui: ^UI, kind: Event_Kind, t: u32, pos: [2]f32, mods: Mods = {}, clicks := 0) {
	r := ui.nodes[t].rect
	append(&ui.events, Event{kind = kind, node = handle(ui, t), pos = pos, local = to_local(ui, t, pos) - {r.x, r.y}, mods = mods, index = clicks})
}

// The node that holds the pointer loses it without a release: a
// Pointer_Cancel for it (while it is still in the tree), and the press ends
// (nothing acts on the release).
@(private)
track_cancel :: proc(ui: ^UI) {
	t := live(ui, ui.tracking)
	if t == 0 do return
	ui.tracking = {}
	if live(ui, ui.pressed) == t {
		ui.pressed = {}
		set_state_chain(ui, .Active, 0)
	}
	track_event(ui, .Pointer_Cancel, t, ui.pointer)
}

pointer_move :: proc(ui: ^UI, pos: [2]f32) {
	record_motion(ui, pos)
	update(ui)
	drag_out_move(ui, pos)
	moved := pos != ui.pointer
	ui.pointer = pos
	over := hit_test(ui, pos)
	set_state_chain(ui, .Hover, over)
	ui.scroll_input.finger = ui.scroll_input.by_finger
	if moved do highlight_hovered(ui, over)
	if t := live(ui, ui.tracking); t != 0 {
		if moved do track_event(ui, .Pointer_Move, t, pos)
		return
	}
	sliding, selecting := live(ui, ui.sliding), live(ui, ui.selecting)
	switch {
	case live(ui, ui.resizing.node) != 0:
		resize_drag(ui, pos)
	case live(ui, ui.scroll_drag.node) != 0:
		scrollbar_drag(ui, pos)
	case sliding != 0:
		slider_drag(ui, sliding, to_local(ui, sliding, pos))
	case selecting != 0:
		select_drag(ui, selecting, pos)
		autoscroll_selection(ui, selecting, pos)
	}
}

// Presses mouse `button` at `pos` with modifiers `mods` held. `clicks`
// counts rapid presses at the same spot (2 = double click): in an input or
// text node they select a word, 3 all of its text. Pressing a button,
// clickable box (or anything inside one) or input focuses it; pressing
// anything else removes focus. Pressing a selectable text node starts a text
// selection, which a drag takes on into the texts around it; pressing anywhere
// else drops it, but on a control that is no field (a button, a menu's item:
// `selected_text` is theirs to copy or quote). With Shift a press in the field
// that holds the selection, or in any text, extends it.
//
// The right button focuses as the left one does (a field takes the caret
// there unless the press is on its selection) and raises a Context_Menu
// event; the middle, back and forward buttons only act on their release
// (Aux_Click). Neither presses anything (:active, actions).
//
// A left press on a node that tracks the pointer (set_track_pointer, or in
// one with no control between) focuses it if it can take focus, else
// removes focus, drops any text selection and raises Pointer_Down; that node
// then holds the pointer until the release (Pointer_Move, Pointer_Up) and
// nothing clicks (no Action, Double_Click, not the clickable box it is in).
// A disabled one takes the press and reports nothing.
pointer_down :: proc(ui: ^UI, pos: [2]f32, button := Mouse_Button.Left, mods: Mods = {}, clicks := 1) {
	commit_preedit(ui) // a press anywhere ends a composition, as in browsers
	if button != .Left {
		aux_down(ui, pos, button, mods)
		return
	}
	record_press(ui, pos, clicks, mods)
	ui.by_pointer = true
	track_cancel(ui) // a press with no release before it (the `down` command)
	pointer_move(ui, pos)
	dismiss_tooltip(ui)
	stop_scrolling_input(ui) // a press stops a flick, as it stops a scrolling page
	// A scrollbar takes the press: focus, selections and the pressed node stay.
	if scrollbar_press(ui, pos) do return
	// So does a resizer.
	if resize_press(ui, pos) do return
	target := hit_test(ui, pos)
	// An editable paragraph's span or link is its text: the press is the
	// paragraph's.
	if o := text_owner(ui, target); o != target && is_rich(ui, o) do target = o
	if backdrop_press(ui, target, pos) do return
	if m := live(ui, ui.scroll_input.edit_menu); m != 0 && !is_ancestor_or_self(ui, m, target) do edit_menu_close(ui)
	defer if ui.pressed != {} do ui.focus_place = {node = ui.pressed} // after the focus moved, which forgets it
	ui.pressed = handle(ui, target)
	ui.press_clicks = clicks
	set_state_chain(ui, .Active, target)
	// A press outside an open dropdown closes it; one in its popup keeps the
	// focus on the dropdown (the option acts on release).
	if d := live(ui, ui.open_dropdown); d != 0 && !is_ancestor_or_self(ui, d, target) do close_dropdown(ui)
	// So does one outside an open popover or menu, and outside its anchor
	// (whose button may close it on release).
	if len(ui.popovers) > 0 do close_popovers_outside(ui, target, true)
	if in_chrome(ui, target) || in_popup(ui, target) do return // window chrome: focus and selections stay
	// In an open menu, a press on what takes no focus (a separator, its
	// padding, a disabled item) leaves focus on its item.
	if open_menu_of(ui, target) != 0 && !focusable(ui, target) do return
	if t := tracker_of(ui, target); t != 0 {
		clear_text_selection(ui)
		tn := handle(ui, t)
		if focusable(ui, t) {
			set_focus(ui, t, false)
		} else {
			blur(ui)
		}
		// Focus moving can remove it (a popover closing on blur).
		if !is_valid(ui, tn) || .Disabled in ui.nodes[t].flags {
			ui.pressed = {} // the release acts on nothing
			return
		}
		ui.pressed, ui.tracking = tn, tn
		track_event(ui, .Pointer_Down, t, pos, mods, clicks)
		return
	}
	dragged := draggable_of(ui, target)
	if dragged != 0 {
		clear_text_selection(ui)
		drag_out_press(ui, dragged, pos)
	}
	// A Shift press in another part of a document, or beside its parts, takes the selection there.
	if f := focused_input(ui); .Shift in mods && clicks == 1 && f != target && document_takes(ui, f, target) {
		ui.pressed = {}
		ui.caret_goal = -1
		select_drag(ui, f, pos)
		ui.selecting = handle(ui, f)
		return
	}
	owner := text_owner(ui, target) // a span selects in its paragraph
	extend := .Shift in mods && clicks == 1
	// With Shift a press on text takes the selection there, whichever it began in.
	from := live(ui, ui.selected)
	extend_text := extend && from != 0 && owner != 0 && selection_takes(ui, owner) && clickable_box_of(ui, target) == 0 && selection_scope(ui, owner) == selection_scope(ui, from)
	// A press on a control that acts (a button, a menu's item) leaves the
	// selection for it to work on (selected_text: "Copy", "Quote").
	acts := target != 0 && focusable(ui, target) && !is_editor(ui, target)
	if !extend_text && !acts && (owner != from || ui.spread.to != {}) do clear_text_selection(ui)
	switch box := clickable_box_of(ui, target); {
	case target != 0 && focusable(ui, target):
		extend &&= target == live(ui, ui.focused)
		set_focus(ui, target, false)
		if is_editor(ui, target) {
			if extend {
				select_drag(ui, target, pos)
			} else {
				select_at(ui, target, pos, clicks)
			}
			ui.selecting = handle(ui, target)
		}
		if ui.nodes[target].kind == .Slider do slider_press(ui, target, to_local(ui, target, pos))
	case box != 0:
		// Inside a clickable box: the box takes the press as a button does
		// (no text selection).
		if focusable(ui, box) {
			set_focus(ui, box, false)
		} else {
			blur(ui)
		}
	case owner != 0 && dragged == 0 && selectable(ui, owner):
		blur(ui)
		if extend_text {
			drag_text_selection(ui, from, pos)
		} else {
			ui.selected = handle(ui, owner)
			select_at(ui, owner, pos, clicks)
		}
		ui.selecting = ui.selected
	case:
		blur(ui)
	}
}

// The field that what node `i` is, or is in, names (set_labelled_by) and that can
// take the focus: a field to type in or a dropdown; 0 for none, and for a control.
@(private)
labelled_field :: proc(ui: ^UI, i: u32) -> u32 {
	if i == 0 || is_operable(ui, event_target(ui, i)) do return 0
	for k in 1 ..< u32(len(ui.nodes)) {
		n := &ui.nodes[k]
		if n.labelled_by == {} || !is_editor(ui, k) && n.kind != .Dropdown do continue
		if l := live(ui, n.labelled_by); l != 0 && is_ancestor_or_self(ui, l, i) && focusable(ui, k) do return k
	}
	return 0
}

// A press of a button other than the left one (pointer_down).
@(private)
aux_down :: proc(ui: ^UI, pos: [2]f32, button: Mouse_Button, mods: Mods) {
	record_aux(ui, pos, button, mods)
	ui.by_pointer = true
	pointer_move(ui, pos)
	dismiss_tooltip(ui)
	if _, _, _, on_bar := scrollbar_at(ui, pos); on_bar do return
	hit := hit_test(ui, pos)
	if hit == 0 || in_chrome(ui, hit) do return // window chrome
	if backdrop_press(ui, hit, pos) do return
	if m := live(ui, ui.scroll_input.edit_menu); m != 0 && !is_ancestor_or_self(ui, m, hit) do edit_menu_close(ui)
	// Any button outside an open dropdown, popover or menu (and its anchor)
	// closes it, as a left press does.
	if d := live(ui, ui.open_dropdown); d != 0 && !is_ancestor_or_self(ui, d, hit) do close_dropdown(ui)
	if len(ui.popovers) > 0 do close_popovers_outside(ui, hit, true)
	target := event_target(ui, hit)
	when PRIMARY_SELECTION do if button == .Middle && drop_text(ui, hit, pos, primary_selection(ui)) {
		n := live(ui, ui.focused)
		ui.nodes[n].anchor = ui.nodes[n].caret
		return
	}
	if button != .Right {
		ui.aux_pressed, ui.aux_button = handle(ui, target), button
		return
	}
	// In a dropdown's popup or an open menu the right button does nothing.
	if in_popup(ui, hit) || open_menu_of(ui, hit) != 0 do return
	// Focus moves as for the left button, so the menu is about what has it;
	// a selection the press is on stays, for the menu to copy.
	if focusable(ui, target) {
		in_selection := false
		in_document := in_document_selection(ui, target)
		if is_editor(ui, target) && (target == live(ui, ui.focused) || in_document) {
			c, a := ui.nodes[target].caret, ui.nodes[target].anchor
			at := i32(offset_at(ui, target, pos))
			in_selection = (c != a || in_document) && at >= min(c, a) && at <= max(c, a)
		}
		if in_document && in_selection {
			set_focus(ui, live(ui, ui.selected), false) // (a button may have it: the part it began in has the keys)
		} else {
			if in_document do clear_text_selection(ui)
			set_focus(ui, target, false)
			if is_editor(ui, target) && !in_selection do select_at(ui, target, pos, 1)
		}
	} else {
		blur(ui)
	}
	append(&ui.events, Event{kind = .Context_Menu, node = handle(ui, target), button = .Right, pos = pos, mods = mods})
	edit_menu_ask(ui, target, pos)
}

// The release of a button other than the left one: an Aux_Click when it
// was pressed on the same node (and that is enabled).
@(private)
aux_up :: proc(ui: ^UI, pos: [2]f32, button: Mouse_Button, mods: Mods) {
	pointer_move(ui, pos)
	pressed := live(ui, ui.aux_pressed)
	if button != ui.aux_button || pressed == 0 do return
	ui.aux_pressed = {}
	target := event_target(ui, hit_test(ui, pos))
	if target != pressed || .Disabled in ui.nodes[target].flags do return
	append(&ui.events, Event{kind = .Aux_Click, node = handle(ui, target), button = button, pos = pos, mods = mods})
}

// Releases mouse `button` at `pos` with modifiers `mods` held: what was
// pressed and released on acts (an Action carries `mods`), a second click
// in a row raises Double_Click.
pointer_up :: proc(ui: ^UI, pos: [2]f32, button := Mouse_Button.Left, mods: Mods = {}) {
	if button != .Left {
		aux_up(ui, pos, button, mods)
		return
	}
	record_release(ui, pos)
	defer drag_out_release(ui, pos)
	ui.scroll_input.hold.on = false // the track's repeat
	ui.scroll_input.auto_live, ui.scroll_input.auto_ms = false, 0
	if live(ui, ui.resizing.node) != 0 {
		resize_drag(ui, pos)
		ui.resizing = {}
		pointer_move(ui, pos)
		return
	}
	if live(ui, ui.scroll_drag.node) != 0 {
		ui.scroll_drag = {}
		ui.dirty += {.Paint}
		pointer_move(ui, pos)
		return
	}
	if live(ui, ui.selecting) != 0 do set_primary_selection(ui)
	ui.selecting = {} // the release itself does not move the caret (keeps double-click selections)
	ui.sliding = {}
	pointer_move(ui, pos)
	if t := live(ui, ui.tracking); t != 0 {
		ui.tracking, ui.pressed = {}, {}
		set_state_chain(ui, .Active, 0)
		track_event(ui, .Pointer_Up, t, pos, mods)
		return
	}
	hit := hit_test(ui, pos)
	press := live(ui, ui.pressed)
	target := actionable(ui, hit)
	pressed := actionable(ui, press)
	node_pressed := handle(ui, press)
	ui.pressed = {}
	set_state_chain(ui, .Active, 0)
	// A second click in a row on the same node is a double click, once
	// what the click itself does is done (its node may be gone then).
	double: Node
	if ui.press_clicks == 2 && press != 0 && !in_chrome(ui, press) && ui.scroll_input.held != .Text { // (a held finger is no double click)
		if t := event_target(ui, hit); t != 0 && t == event_target(ui, press) && .Disabled not_in ui.nodes[t].flags do double = handle(ui, t)
	}
	defer if is_valid(ui, double) do append(&ui.events, Event{kind = .Double_Click, node = double, pos = pos, mods = mods})
	if target != 0 && target == pressed && .Disabled not_in ui.nodes[target].flags {
		emit_action(ui, target, mods = mods)
		// Choosing a dropdown's option removes its popup, and the node with it.
		if !is_valid(ui, node_pressed) do return
	}
	// A click on the text that names a field goes to the field, as on HTML's <label for>.
	if target == 0 && pressed == 0 && selection_shown(ui) == "" do if f := labelled_field(ui, press); f != 0 && f == labelled_field(ui, hit) {
		clear_text_selection(ui)
		set_focus(ui, f, false)
		bring_into_view(ui, f)
		return
	}
	// A checkbox or toggle flips when pressed and released on it.
	if press != 0 && press == hit && is_checkable(ui.nodes[press].kind) do toggle_checked(ui, press)
	// A link in an editable paragraph: the press placed the caret, and the app may
	// follow it.
	if press != 0 && hit != 0 && ui.nodes[hit].kind == .Link && is_rich(ui, press) && .Disabled not_in ui.nodes[press].flags && text_owner(ui, hit) == press && ui.press_clicks == 1 && ui.nodes[press].caret == ui.nodes[press].anchor && ui.scroll_input.held != .Text {
		emit_action(ui, hit, mods = mods)
		if !is_valid(ui, node_pressed) do return
	}
	// A radio or tab is chosen when pressed and released on it.
	if press != 0 && press == hit {
		if g := choice_group(ui, press); g != 0 do choose_choice(ui, g, item_index(ui, press))
	}
	// A dropdown opens (or closes) when pressed and released on it.
	if press != 0 && press == hit && ui.nodes[press].kind == .Dropdown {
		if live(ui, ui.open_dropdown) == press {
			close_dropdown(ui)
		} else {
			open_dropdown(ui, press)
		}
	}
	// A menu item with a submenu opens it.
	if press != 0 && press == hit && ui.nodes[press].kind == .Menu_Item && .Disabled not_in ui.nodes[press].flags do menu_item_clicked(ui, press)
}

// Ends the press that is down without a release: the platform took the
// pointer away (a browser's pointercancel or lost capture, the window losing
// focus) and that is no confirmation of the press, so nothing acts (no
// Action, no checkbox flips, no dropdown opens). What a drag already did
// stays (a slider's value, a resize, a scroll, a selection); the drag ends,
// and a node that held the pointer gets a Pointer_Cancel.
pointer_cancel :: proc(ui: ^UI) {
	record_cancel(ui)
	track_cancel(ui)
	if ui.drag_out.phase != .Going do ui.drag_out.phase = .None
	ui.scroll_input.hold.on = false
	ui.scroll_input.auto_live, ui.scroll_input.auto_ms = false, 0
	ui.resizing = {}
	if live(ui, ui.scroll_drag.node) != 0 {
		ui.scroll_drag = {}
		ui.dirty += {.Paint}
	}
	ui.selecting = {}
	ui.sliding = {}
	ui.pressed = {}
	ui.aux_pressed = {}
	set_state_chain(ui, .Active, 0)
}

// Files (or text) dropped on the window at `pos`: a Drop event for the node
// there (event_target; the root outside any). The files and text are copied:
// the event holds them until the batch that holds it is handled. Text
// dropped on an editable input or textarea goes in where it fell instead
// (drop_text: a Change event, no Drop).
pointer_drop :: proc(ui: ^UI, pos: [2]f32, files: []User_File, text := "") {
	record_drop(ui, pos, files)
	pointer_move(ui, pos)
	if len(files) == 0 && text == "" do return
	hit := hit_test(ui, pos)
	if len(files) == 0 && hit != 0 && drop_text(ui, hit, pos, text) do return
	target := event_target(ui, hit) if hit != 0 else ui.root
	if in_chrome(ui, target) do target = ui.root
	ev := Event{kind = .Drop, node = handle(ui, target), pos = pos, text = clone(text, ui.allocator)}
	if len(files) > 0 {
		ev.files = make([]User_File, len(files), ui.allocator)
		for f, k in files do ev.files[k] = {name = clone(f.name, ui.allocator), data = clone_slice(f.data, ui.allocator) if f.data != nil else nil, size = f.size}
	}
	append(&ui.events, ev)
}

// Lets go of what an event holds (a Drop event's files and text): it is
// handled, or dropped unhandled.
@(private)
free_event :: proc(ui: ^UI, ev: Event) {
	if ev.kind != .Drop && ev.kind != .Replace && ev.source != .Command && ev.source != .Files do return
	for f in ev.files {
		delete(f.name, ui.allocator)
		delete(f.data, ui.allocator)
	}
	delete(ev.files, ui.allocator)
	delete(ev.text, ui.allocator)
}

// Empties a list of events (`ui.events`, `ui.batch`), letting go of what
// they hold.
@(private)
clear_events :: proc(ui: ^UI, events: ^[dynamic]Event) {
	for ev in events do free_event(ui, ev)
	clear(events)
}

// A key press from the keyboard or the `key` command. The focused input uses
// editing keys, Tab and Shift+Tab move focus, Enter and Space press the
// focused button or clickable box, PageUp and the like scroll (key_scroll);
// any other key becomes a Key event for the app. `repeat`: the key is held
// down, and this is not its first press; `char`: the character it types (0:
// none).
key_down :: proc(ui: ^UI, key: Key, mods: Mods = {}, repeat := false, char: rune = 0) {
	update(ui)
	ui.altgr = false
	ui.by_pointer = false
	late_commit_clear(ui)
	record_key(ui, key, mods)
	shown := live(ui, ui.tooltip) != 0
	dismiss_tooltip(ui)
	if shown && key == .Escape && mods == {} do return // Escape hid it: nothing else (WCAG 1.4.13)
	f := live(ui, ui.focused)
	vertical := f != 0 && focused_input(ui) == f && vertical_text(ui, f)
	command := edit_command(ui.edit_system, logical_arrow(ui.nodes[f].style.writing_mode, key) if vertical else key, mods)
	if command == .Paste && pastes_image(ui) {
		append(&ui.events, Event{kind = .Paste_Image, node = handle(ui, f if f != 0 else ui.root), mods = mods})
		return
	}
	if focused_input(ui) == f && f != 0 {
		node := handle(ui, f)
		if edit_key(ui, f, key, mods) {
			_, part := document_spread(ui)
			if part == 0 && is_valid(ui, node) do part = focused_input(ui)
			if (command != .None || key == .Enter) && part != 0 do reveal_caret(ui, part)
			if command == .Select_All || command <= .Text_End && .Shift in mods do set_primary_selection(ui)
			return
		}
		f = live(ui, ui.focused) // (the caret may have gone to an end of a document's selection)
	}
	if _, part := document_spread(ui); part != 0 { // the app hears of it too, and cuts
		if command == .Copy || command == .Cut do copy_selection(ui)
	} else if command == .Copy && selection_shown(ui) != "" {
		copy_selection(ui)
		return
	}
	// Held, Space presses once, as it does at its release in browsers (Enter
	// presses again and again).
	if repeat && key == .Space && mods == {} && f != 0 && space_presses(ui, f) do return
	if f != 0 && ui.nodes[f].kind == .Dropdown && dropdown_key(ui, f, key, mods, repeat, char) do return
	if f != 0 && ui.nodes[f].kind == .Slider && slider_key(ui, f, key, mods) do return
	if f != 0 && choice_group(ui, f) != 0 && choice_key(ui, f, key, mods) do return
	if f != 0 && len(ui.popovers) > 0 && menu_key(ui, f, key, mods, repeat, char) do return
	if key == .Escape && mods == {} && dismiss_top_popover(ui) do return
	if key == .Escape && mods == {} && dismiss_top_modal(ui) do return
	if key == .Tab && mods - {.Shift} == {} && !(f != 0 && focused_input(ui) == f && field_opts(ui, f).document != {}) {
		focus_step(ui, .Shift in mods)
		return
	}
	if f != 0 && is_checkable(ui.nodes[f].kind) && mods == {} && key == .Space {
		toggle_checked(ui, f)
		return
	}
	if f != 0 && acts_as_button(ui, f) && mods == {} && (key == .Enter || key == .Space) {
		if .Disabled not_in ui.nodes[f].flags && ui.nodes[f].action.type != nil do emit_action(ui, f, key, repeat = repeat)
		return
	}
	if f != 0 && ui.nodes[f].kind == .Link && mods == {} && key == .Enter {
		if .Disabled not_in ui.nodes[f].flags do emit_action(ui, f, key, repeat = repeat)
		return
	}
	if f != 0 && mods == {} && len(ui.lists) > 0 && list_key(ui, f, key) do return
	if mods == {} && key_scroll(ui, f, key) do return
	if (key == .Menu && mods == {}) || (key == .F10 && mods == {.Shift}) {
		// The keyboard's context menu: for the focused node, shown at the
		// middle of what shows of it.
		n := f if f != 0 else ui.root
		pos, visible := aim_point(ui, n)
		if !visible do pos = {}
		append(&ui.events, Event{kind = .Context_Menu, node = handle(ui, n), button = .Right, pos = pos})
		edit_menu_ask(ui, n, pos, key = true)
		return
	}
	append(&ui.events, Event{kind = .Key, node = handle(ui, f if f != 0 else ui.root), key = key, command = command, mods = mods, char = char if mods & TYPING_BLOCKERS == {} else 0, repeat = repeat})
	ui.altgr = f != 0 && focused_input(ui) == f && may_be_altgr(key, mods)
}

// Space presses, flips, chooses or opens node `f`.
@(private = "file")
space_presses :: proc(ui: ^UI, f: u32) -> bool {
	k := ui.nodes[f].kind
	return acts_as_button(ui, f) || is_checkable(k) || k == .Dropdown || k == .Radio || k == .Tab || k == .Menu_Item
}

// Text typed right after a printable key pressed with Ctrl+Alt into a field
// (may_be_altgr) is that key's: AltGr typed it. Its Key event is no
// shortcut for the app, and a recording keeps the text alone.
@(private)
take_back_altgr :: proc(ui: ^UI) {
	if !ui.altgr do return
	ui.altgr = false
	// Only key_down adds Key events, and it starts over: the last is the key's.
	for k := len(ui.events) - 1; k >= 0; k -= 1 {
		if ui.events[k].kind != .Key do continue
		ordered_remove(&ui.events, k)
		break
	}
	record_take_back_key(ui)
}

// A button's (or clickable box's) action: an Action event for the app
// (`key`: the key that pressed it, .None for a click; `repeat`: held down), except the title
// bar's buttons, which Gler handles itself.
@(private)
emit_action :: proc(ui: ^UI, i: u32, key := Key.None, mods: Mods = {}, repeat := false) {
	a := ui.nodes[i].action
	if a.type == Dropdown_Choice {
		// An option of the open popup: its dropdown is the popup's parent.
		choose_option(ui, ui.nodes[ui.nodes[i].parent].parent, int(a.value))
		return
	}
	if a.type == Window_Button {
		window_button(ui, Window_Button(a.value))
		return
	}
	if ui.nodes[i].kind == .Menu_Item do menu_chosen(ui, i)
	if a.type == Edit_Action {
		edit_menu_do(ui, Edit_Action(a.value))
		return
	}
	append(&ui.events, Event{kind = .Action, node = handle(ui, i), action = a, key = key, mods = mods, repeat = repeat})
}

// Clicks the center of `node` the way a mouse would: scroll it into view if
// a scroll container hides it, then move, press, release at the center of its
// visible part (a span's: of its first box that shows), with mouse `button`
// and modifiers `mods` held, `clicks` times in a row (2: a double click). A
// node the update before the click removes (a refreshed list's row) is
// `.Hidden`: its slot may hold another node by then, which the click must not
// reach.
click :: proc(ui: ^UI, node: Node, button := Mouse_Button.Left, mods: Mods = {}, clicks := 1, loc := #caller_location) -> Click_Result {
	i := index_of(ui, node, loc)
	center, result := click_point(ui, node)
	if result != .Clicked do return result
	// Pressing can remove the node (an option of a dropdown's popup): ask
	// before.
	target := actionable(ui, i)
	disabled := .Disabled in ui.nodes[i].flags || (target != 0 && .Disabled in ui.nodes[target].flags)
	click_at(ui, center, button, mods, clicks)
	return .Disabled if disabled else .Clicked
}

// Presses and releases `button` at `pos`, `clicks` times in a row.
@(private)
click_at :: proc(ui: ^UI, pos: [2]f32, button: Mouse_Button, mods: Mods, clicks: int) {
	for k in 1 ..= max(clicks, 1) {
		pointer_down(ui, pos, button, mods, k)
		pointer_up(ui, pos, button, mods)
	}
}

// Drags with the left button from `from` to `to`: presses, moves there in
// steps (about DRAG_STEP px each, at most 64 of them: as a hand moves, so
// hover and autoscroll follow), releases.
@(private)
drag :: proc(ui: ^UI, from, to: [2]f32) {
	DRAG_STEP :: 16
	pointer_down(ui, from)
	d := to - from
	steps := clamp(int(max(abs(d.x), abs(d.y)) / DRAG_STEP), 1, 64)
	for k in 1 ..= steps do pointer_move(ui, from + d * f32(k) / f32(steps))
	pointer_up(ui, to)
}

// Where a click on `node` lands (aim_point), with it scrolled into view
// first: `.Clicked` when it would land on it, else why not.
@(private)
click_point :: proc(ui: ^UI, node: Node) -> (center: [2]f32, result: Click_Result) {
	i := node.index
	update(ui)
	if !is_valid(ui, node) do return {}, .Hidden
	r := ui.nodes[i].rect
	if r.w <= 0 || r.h <= 0 || hidden(ui, i) do return {}, .Hidden
	bring_into_view(ui, i)
	if !is_valid(ui, node) do return {}, .Hidden
	shown: bool
	center, shown = aim_point(ui, i)
	if !shown do return {}, .Hidden // outside the window
	if !is_ancestor_or_self(ui, i, hit_test(ui, center)) do return center, .Covered
	if _, _, _, on_bar := scrollbar_at(ui, center); on_bar do return center, .Covered
	return center, .Clicked
}

// Where on the screen (window px) a click on node `i` lands: the center of
// its visible part, through its transforms. A transform can move the node
// into the window from where layout put it, so the window cuts the box only
// when nothing transforms it, and the point is then checked on the screen.
// False when no part of it is in the window. `click`, `hover` and what the
// tree and `check` say is clipped all go by it.
@(private)
aim_point :: proc(ui: ^UI, i: u32, memo: ^Tree_Memo = nil) -> (center: [2]f32, ok: bool) {
	window := Rect{0, 0, ui.size.x, ui.size.y}
	v := aim_rect(ui, i, memo)
	m := raster.IDENTITY
	if under_transform(ui, i, memo) do m = full_xf(ui, i, 1)
	if m == raster.IDENTITY do v = intersect(v, window)
	if v.w <= 0 || v.h <= 0 do return
	center = {v.x + v.w / 2, v.y + v.h / 2}
	if m != raster.IDENTITY do center = raster.affine_apply(m, center.x, center.y)
	return center, inside(window, center)
}

// Node `i`'s box in its layout space cut by its clipping ancestors (see
// clip_parent), not by the window: transforms may still bring it in.
@(private)
clipped_rect :: proc(ui: ^UI, i: u32) -> Rect {
	return clip_by_ancestors(ui, i, ui.nodes[i].rect)
}

// Rect `r` of node `i` cut by `i`'s clipping ancestors.
@(private = "file")
clip_by_ancestors :: proc(ui: ^UI, i: u32, r: Rect, memo: ^Tree_Memo = nil) -> Rect {
	e := cut_edges(edges_of(r), clip_edges(ui, clip_parent(ui, i), memo_above(ui, memo, i)))
	return r if e == edges_of(r) else Rect{e[0], e[1], max(0, e[2] - e[0]), max(0, e[3] - e[1])}
}

@(private = "file")
Edges :: [4]f32 // x0, y0, x1, y1

@(private = "file")
edges_of :: proc(r: Rect) -> Edges {
	return {r.x, r.y, r.x + r.w, r.y + r.h}
}

@(private = "file")
cut_edges :: proc(a, b: Edges) -> Edges {
	return {max(a[0], b[0]), max(a[1], b[1]), min(a[2], b[2]), min(a[3], b[3])}
}

// What box `a` and the ones that clip it leave of what is in it (`above`:
// those already worked out).
@(private = "file")
clip_edges :: proc(ui: ^UI, a: u32, above: []Above) -> Edges {
	e := Edges{min(f32), min(f32), max(f32), max(f32)}
	for a := a; a != 0; a = clip_parent(ui, a) {
		#reverse for up in above do if up.node == a do return cut_edges(e, up.clip)
		if clips(ui, a) do e = cut_edges(e, edges_of(padding_box(ui, a)))
	}
	return e
}

// What a click on node `i` aims at the center of: its clipped_rect, or a
// span's first box that shows (a wrapped span's bounds hold other text).
// `memo` keeps the boxes from one span of a paragraph to the next.
@(private)
aim_rect :: proc(ui: ^UI, i: u32, memo: ^Tree_Memo = nil) -> Rect {
	if !is_span(ui.nodes[i].kind) do return clip_by_ancestors(ui, i, ui.nodes[i].rect, memo)
	if memo == nil {
		for b in span_boxes(ui, ui.nodes[i].parent) {
			if b.node != i do continue
			v := clip_by_ancestors(ui, i, b.rect)
			if v.w > 0 && v.h > 0 do return v
		}
		return {}
	}
	for k := memo_first(ui, memo, i); k >= 0; k = memo.boxes[k].next {
		v := clip_by_ancestors(ui, i, memo.boxes[k].rect, memo)
		if v.w > 0 && v.h > 0 do return v
	}
	return {}
}

// The first of span `i`'s boxes in `memo`, -1 when it has none.
@(private)
memo_first :: proc(ui: ^UI, memo: ^Tree_Memo, i: u32) -> int {
	if memo.para != ui.nodes[i].parent {
		memo.para = ui.nodes[i].parent
		clear(&memo.boxes)
		if memo.first == nil do memo.first = make([]i32, len(ui.nodes), ui.allocator)
		for c := ui.nodes[memo.para].first_child; c != 0; c = ui.nodes[c].next_sibling do memo.first[c] = 0
		for b in span_boxes(ui, memo.para) do append(&memo.boxes, Memo_Box{b, -1})
		#reverse for &b, k in memo.boxes {
			b.next = int(memo.first[b.node]) - 1
			memo.first[b.node] = i32(k + 1)
		}
	}
	return int(memo.first[i]) - 1
}

// What a walk down the tree (a snapshot) found for the nodes it is under and
// for the paragraph it is in, so that it looks up the tree once a parent,
// not once a node, and for a paragraph's boxes once, not once a span. The
// tree must not change during the walk.
@(private)
Tree_Memo :: struct {
	para:  u32,
	boxes: [dynamic]Memo_Box, // in reading order
	first: []i32,             // each span's first, plus one, by node index
	above: [dynamic]Above,    // the parent of the node last asked about, under its ancestors
}

// What node `node` and its ancestors do to what is in it.
@(private)
Above :: struct {
	node:  u32,
	moved: bool,   // one is transformed
	clip:  [4]f32, // what they leave of it: x0, y0, x1, y1
	row:   [2]f32, // the shift of the list row it is in (list_row_shift)
}

// The ancestors of node `i`, none without a memo.
@(private)
memo_above :: proc(ui: ^UI, memo: ^Tree_Memo, i: u32) -> []Above {
	if memo == nil || ui.nodes[i].parent == 0 do return nil
	p := ui.nodes[i].parent
	#reverse for up, k in memo.above do if up.node == p {
		resize(&memo.above, k + 1)
		return memo.above[:]
	}
	above := memo_above(ui, memo, p)
	if above == nil do clear(&memo.above)
	it := above[len(above) - 1] if len(above) > 0 else Above{}
	it.node = p
	it.moved ||= is_transformed(ui, ui.nodes[p].style)
	it.clip = clip_edges(ui, p, above)
	if .List_Row in ui.nodes[p].flags do it.row = row_scroll(ui, p)
	append(&memo.above, it)
	return memo.above[:]
}

// Whether node `i` or an ancestor is transformed; without a memo, whether
// one could be.
@(private = "file")
under_transform :: proc(ui: ^UI, i: u32, memo: ^Tree_Memo) -> bool {
	if memo == nil do return true
	above := memo_above(ui, memo, i)
	return (len(above) > 0 && above[len(above) - 1].moved) || is_transformed(ui, ui.nodes[i].style)
}

@(private)
Memo_Box :: struct {
	using box: Span_Box,
	next:      int, // the same span's next, -1: none
}

@(private)
tree_memo :: proc(ui: ^UI) -> Tree_Memo {
	return {boxes = make([dynamic]Memo_Box, ui.allocator), above = make([dynamic]Above, ui.allocator)}
}

@(private)
tree_memo_free :: proc(m: ^Tree_Memo) {
	delete(m.first, m.boxes.allocator)
	delete(m.boxes)
	delete(m.above)
}

// The node drawn at window point `pos` (what a click there would press).
node_at :: proc(ui: ^UI, pos: [2]f32) -> (Node, bool) {
	update(ui)
	i := hit_test(ui, pos)
	if i == 0 do return {}, false
	return handle(ui, i), true
}

// Deepest visible node under `pos`, topmost first: layers (positioned boxes)
// from the top, then the flow (later siblings on top), then layers below it,
// then the window. 0 if outside the window. Content clipped away by a scroll
// container cannot be hit. While a dialog is open, everything outside it
// (except the title bar) hits the dialog: its backdrop covers the window.
@(private)
hit_test :: proc(ui: ^UI, pos: [2]f32) -> u32 {
	h := event_node(ui, hit_tree(ui, pos)) // generated content hits as its element
	if h != 0 && !reachable(ui, h) do return top_modal(ui)
	return h
}

@(private)
hit_tree :: proc(ui: ^UI, pos: [2]f32) -> u32 {
	if !inside(Rect{0, 0, ui.size.x, ui.size.y}, pos) do return 0
	// A root that is `display: none` shows nothing to hit (its subtree keeps
	// the boxes of its last layout: stale).
	if .Undisplayed in ui.nodes[ui.root].flags do return ui.root
	if h := hit_stack(ui, ui.root, pos, pos); h != 0 do return h
	return ui.root
}

@(private = "file")
inside :: proc(r: Rect, pos: [2]f32) -> bool {
	return pos.x >= r.x && pos.x < r.x + r.w && pos.y >= r.y && pos.y < r.y + r.h
}

// Stacking context `c` at window point `pos` (`p` in its parent's space),
// topmost first: its layers over its flow, its flow, its negative z-index
// layers, then its own box; nothing outside its clip-path. Without `own`
// only its layers: the point is outside what cuts `c` itself (hit_layer).
@(private = "file")
hit_stack :: proc(ui: ^UI, c: u32, pos, p: [2]f32, own := true) -> u32 {
	q := p
	if is_transformed(ui, ui.nodes[c].style) {
		inv, ok := raster.affine_invert(node_matrix(ui, c, 1))
		if !ok do return 0
		q = raster.affine_apply(inv, p.x, p.y)
	}
	if !clip_allows(ui, c, q) do return 0
	layers := scope_layers(ui, c)
	neg := negative_layers(ui, layers)
	for k := len(layers) - 1; k >= neg; k -= 1 {
		if h := hit_layer(ui, layers[k], pos); h != 0 do return h
	}
	if own do if h := hit_children(ui, c, q); h != 0 do return h
	for k := neg - 1; k >= 0; k -= 1 {
		if h := hit_layer(ui, layers[k], pos); h != 0 do return h
	}
	if own && hits_self(ui, c, q) do return c
	return 0
}

// Layer `l` at window point `pos`: within its clip chain (each rounded or
// rotated clip by its shape, as `hit_children` cuts the flow), through its
// ancestors' transforms. The layers a context stacks are cut by their own
// chains, as they are painted: a menu opened in a sticky cell shows past the
// scroll box that cuts the cell, and is hit there.
@(private = "file")
hit_layer :: proc(ui: ^UI, l: u32, pos: [2]f32) -> u32 {
	if ui.nodes[l].kind == .Tooltip do return 0 // the pointer passes through tooltips
	own := inside(layer_clip(ui, l), pos)
	for a := layer_clip_shape(ui, l); own && a != 0; a = layer_clip_shape(ui, a) {
		own = inside_rounded(padding_box(ui, a), padding_radii(ui, a), to_local(ui, a, pos))
	}
	// (Past its own clip only what is out of its flow can be: .Out_Below.)
	if !own && !(creates_context(ui, l) && .Out_Below in ui.nodes[l].bits) do return 0
	p := pos
	if m := ancestor_xf(ui, l, 1); m != raster.IDENTITY {
		inv, ok := raster.affine_invert(m)
		if !ok do return 0
		p = raster.affine_apply(inv, pos.x, pos.y)
	}
	if creates_context(ui, l) do return hit_stack(ui, l, pos, p, own)
	return hit_node(ui, l, p)
}

// Node `i`'s flow children at `p` in `i`'s space: a clipping box hides them
// outside its (rounded) padding box. A long run of them in order along an
// axis (`row_index`) is searched by bisection for the ones whose ink spans
// `p` along it.
@(private = "file")
hit_children :: proc(ui: ^UI, i: u32, p: [2]f32) -> u32 {
	if clips(ui, i) && !inside_rounded(padding_box(ui, i), padding_radii(ui, i), p) do return 0
	if ui.nodes[i].kind == .Text && has_spans(ui, i) {
		// A paragraph: its spans are parts of its lines (span_at), its other
		// children boxes.
		for c := ui.nodes[i].last_child; c != 0; c = ui.nodes[c].prev_sibling {
			if is_span(ui.nodes[c].kind) || misses_ink(ui, c, p) || is_layer(ui, c) do continue
			if h := hit_node(ui, c, p); h != 0 do return h
		}
		return span_at(ui, i, p)
	}
	kids, axis, state := row_index(ui, i, 0)
	if state != .Ordered {
		n := 0
		for c := ui.nodes[i].last_child; c != 0; c = ui.nodes[c].prev_sibling {
			n += 1
			if !misses_ink(ui, c, p) && !is_layer(ui, c) { // layers are hit as layers
				if h := hit_node(ui, c, p); h != 0 do return h
			}
		}
		if state == .None && n >= ROW_INDEX_MIN do row_index_note(ui, i)
		return 0
	}
	// Past the last kid whose ink ends at or before `p`, before the first
	// that starts after it.
	q := p[axis]
	lo, hi := 0, len(kids)
	for lo < hi {
		mid := (lo + hi) / 2
		s, l := axis_span(shown_ink(ui, kids[mid]), axis)
		if q >= s + l {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	first := lo
	hi = len(kids)
	for lo < hi {
		mid := (lo + hi) / 2
		s, _ := axis_span(shown_ink(ui, kids[mid]), axis)
		if q < s {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	when CHECKED {
		for c, k in kids do if k < first || k >= lo do assert(misses_ink(ui, c, p), "gler: bisection skipped a child that a point hits")
	}
	for k := lo - 1; k >= first; k -= 1 {
		c := kids[k]
		if misses_ink(ui, c, p) do continue
		if h := hit_node(ui, c, p); h != 0 do return h
	}
	return 0
}

// Node `c`'s ink holds its box and its flow's: a point that lies outside it
// hits none of them. (Stated so that an ink which overflowed to infinity or
// NaN skips nothing, as paint's culling.)
@(private = "file")
misses_ink :: #force_inline proc(ui: ^UI, c: u32, p: [2]f32) -> bool {
	ink := shown_ink(ui, c)
	return p.x < ink.x || p.y < ink.y || p.x >= ink.x + ink.w || p.y >= ink.y + ink.h
}

// Node `i` and its flow at `p` in its parent's space (a transform maps it
// back).
@(private = "file")
hit_node :: proc(ui: ^UI, i: u32, p: [2]f32) -> u32 {
	if ui.nodes[i].style.display == .None do return 0
	q := p
	if is_transformed(ui, ui.nodes[i].style) {
		inv, ok := raster.affine_invert(node_matrix(ui, i, 1))
		if !ok do return 0
		q = raster.affine_apply(inv, p.x, p.y)
	}
	if h := hit_children(ui, i, q); h != 0 do return h
	if hits_self(ui, i, q) do return i
	return 0
}

@(private = "file")
hits_self :: proc(ui: ^UI, i: u32, q: [2]f32) -> bool {
	s, r := ui.nodes[i].style, ui.nodes[i].rect
	return inside(r, q) && s.visibility == .Visible && s.pointer_events == .Auto && (s.radius == 0 || inside_rounded(r, box_radii(ui, s, r.w, r.h), q))
}

// Nearest ancestor-or-self that carries an action, 0 when a control without
// one comes first: an input or a checkbox inside a clickable box keeps its
// own clicks.
@(private)
actionable :: proc(ui: ^UI, i: u32) -> u32 {
	for n := i; n != 0; n = ui.nodes[n].parent {
		if ui.nodes[n].action.type != nil do return n
		if is_control(ui.nodes[n].kind) do return 0
	}
	return 0
}

// The clickable box that takes presses on node `i` (itself, or the box it
// is in with no control between), 0 for none.
@(private)
clickable_box_of :: proc(ui: ^UI, i: u32) -> u32 {
	a := actionable(ui, i)
	return a if a != 0 && is_clickable_box(ui, a) else 0
}

@(private)
is_ancestor_or_self :: proc(ui: ^UI, ancestor, i: u32) -> bool {
	for n := i; n != 0; n = ui.nodes[n].parent do if n == ancestor do return true
	return false
}

// Not seen: `visibility: hidden`, or inside a `display: none` subtree.
@(private)
hidden :: proc(ui: ^UI, i: u32) -> bool {
	if ui.nodes[i].style.visibility == .Hidden do return true
	for n := i; n != 0; n = ui.nodes[n].parent do if ui.nodes[n].style.display == .None do return true
	return false
}

// Moves `flag` (Hover or Active) to `target` and its ancestors, like CSS.
// Disabled nodes never become active. Only the nodes that hold it now (the
// chain it was last moved to, `ui.state_chains`) can lose it.
@(private)
set_state_chain :: proc(ui: ^UI, flag: Node_Flag, target: u32, still := false) {
	assert(flag == .Hover || flag == .Active)
	chain := &ui.state_chains[0 if flag == .Hover else 1]
	for h in chain {
		// A node removed since holds no flags (`live` is 0 for it).
		if n := live(ui, h); n != 0 && flag in ui.nodes[n].flags && !is_ancestor_or_self(ui, n, target) {
			ui.nodes[n].flags -= {flag}
			restyle_flag(ui, n, flag)
		}
	}
	clear(chain)
	if chain.allocator.procedure == nil do chain^ = make([dynamic]Node, ui.allocator)
	for n := target; n != 0; n = ui.nodes[n].parent {
		if flag == .Active && .Disabled in ui.nodes[n].flags do continue
		if flag not_in ui.nodes[n].flags {
			ui.nodes[n].flags += {flag}
			restyle_flag(ui, n, flag)
		}
		append(chain, handle(ui, n))
	}
	when CHECKED {
		for i in 1 ..< len(ui.nodes) {
			if flag not_in ui.nodes[i].flags do continue
			held := false
			for n in chain do held ||= live(ui, n) == u32(i)
			assert(held, "gler: a node holds :hover or :active off the pointer's chain")
		}
	}
	if flag == .Hover {
		tooltip_hover(ui, target, still)
	}
}

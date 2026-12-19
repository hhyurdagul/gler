#+build linux
package skald

import "core:unicode/utf8"

// Events

@(private)
a11y_events :: proc(ui: ^UI, cur: []Accessible) {
	b := &ui.a11y_backend
	prev := b.tree
	gained := i32(-1) // the newly focused node: announced last, after the old one lost focus
	// Bounds change with every scroll and animation, and update no
	// client's cache: sent only to a listener that asked for them (as
	// at-spi2-core's bridge does; screen readers do not).
	bounds := a11y_wanted(b, "Object", "BoundsChanged")
	for ch in a11y_diff(prev, cur, b.at) {
		a := &cur[ch.index]
		path := a11y_path(a.node)
		if .Added in ch.kinds {
			if .Focused in a.states do gained = ch.index
			continue
		}
		p := &prev[b.at[a.node.index]] // there: not Added
		if .Children in ch.kinds do a11y_children_events(b, prev, cur, p, a, path)
		if .Role in ch.kinds {
			w := a11y_event(b, path, ATSPI_EVENT, "PropertyChange", "accessible-role", 0, 0, "u")
			dbus_w_u32(&w, ATSPI_ROLES[a.role])
			a11y_event_end(&w)
		}
		if .Name in ch.kinds do a11y_event_str(b, path, "PropertyChange", "accessible-name", a.name)
		if .Description in ch.kinds do a11y_event_str(b, path, "PropertyChange", "accessible-description", a.description)
		if .Value in ch.kinds {
			switch {
			case .Editable in a.states || a.role == .Combo_Box: // a combo box's text is its choice
				a11y_text_events(b, p, a, path)
			case a.role == .Slider:
				w := a11y_event(b, path, ATSPI_EVENT, "PropertyChange", "accessible-value", 0, 0, "d")
				dbus_w_f64(&w, a.range[0])
				a11y_event_end(&w)
			}
		}
		if ch.kinds & {.States, .Bounds, .Description} != {} {
			// Every AT-SPI state that flipped, those derived from others,
			// the bounds (showing) and the description (has-tooltip)
			// included: clients cache the set and update it only from
			// these events.
			now := a11y_state_set(ui, a)
			for st in a11y_state_set(ui, p) ~ now {
				if st == .Focused && st in now {
					gained = ch.index
				} else {
					a11y_event_int(b, path, ATSPI_EVENT, "StateChanged", ATSPI_STATE_NAMES[st], i32(st in now))
				}
			}
		}
		if .Bounds in ch.kinds && bounds {
			w := a11y_event(b, path, ATSPI_EVENT, "BoundsChanged", "", 0, 0, "(iiii)")
			a11y_w_rect(&w, a.bounds, a11y_window_pos(ui))
			a11y_event_end(&w)
		}
	}
	if gained >= 0 {
		path := a11y_path(cur[gained].node)
		a11y_event_int(b, path, ATSPI_EVENT, "StateChanged", "focused", 1)
		a11y_event_int(b, path, "org.a11y.atspi.Event.Focus", "Focus", "", 0)
	}
}

// ChildrenChanged for the children `a` lost (by their old index) and gained.
@(private)
a11y_children_events :: proc(b: ^A11y_Backend, prev, cur: []Accessible, p, a: ^Accessible, path: string) {
	before := make(map[Node]struct{}, len(p.children), context.temp_allocator)
	after := make(map[Node]struct{}, len(a.children), context.temp_allocator)
	for k in p.children do before[prev[k].node] = {}
	for k in a.children do after[cur[k].node] = {}
	// Last first: each index is where the child was before the ones removed
	// ahead of it (clients drop it from their lists as they go).
	#reverse for k, j in p.children {
		if prev[k].node in after do continue
		w := a11y_event(b, path, ATSPI_EVENT, "ChildrenChanged", "remove", i32(j), 0, "(so)")
		a11y_w_ref(&w, b.bus.name, a11y_path(prev[k].node))
		a11y_event_end(&w)
	}
	for k, j in a.children {
		if cur[k].node in before do continue
		w := a11y_event(b, path, ATSPI_EVENT, "ChildrenChanged", "add", i32(j), 0, "(so)")
		a11y_w_ref(&w, b.bus.name, a11y_path(cur[k].node))
		a11y_event_end(&w)
	}
}

// A field's edit as the text removed and inserted where they differ (in
// characters), then the caret and the selection.
@(private)
a11y_text_events :: proc(b: ^A11y_Backend, p, a: ^Accessible, path: string) {
	old, now := p.value, a.value
	if old != now {
		pre, suf := common_ends(old, now)
		at := a11y_chars(old, pre)
		if gone := old[pre:len(old) - suf]; gone != "" {
			w := a11y_event(b, path, ATSPI_EVENT, "TextChanged", "delete", at, i32(utf8.rune_count_in_string(gone)), "s")
			dbus_w_str(&w, gone)
			a11y_event_end(&w)
		}
		if added := now[pre:len(now) - suf]; added != "" {
			w := a11y_event(b, path, ATSPI_EVENT, "TextChanged", "insert", at, i32(utf8.rune_count_in_string(added)), "s")
			dbus_w_str(&w, added)
			a11y_event_end(&w)
		}
	}
	caret := a11y_chars(now, int(a.caret))
	if caret != a11y_chars(old, int(p.caret)) {
		a11y_event_int(b, path, ATSPI_EVENT, "TextCaretMoved", "", caret)
	}
	if (a.caret != a.anchor || p.caret != p.anchor) && (a.caret != p.caret || a.anchor != p.anchor) {
		a11y_event_int(b, path, ATSPI_EVENT, "TextSelectionChanged", "", 0)
	}
}

// Window Activate/Deactivate when the window gains or loses input focus.
@(private)
a11y_window_events :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	active := a11y_active(ui)
	if active == b.active || len(b.tree) == 0 do return
	b.active = active
	path := a11y_path(b.tree[0].node)
	a11y_event_int(b, path, ATSPI_EVENT, "StateChanged", "active", i32(active))
	w := a11y_event(b, path, "org.a11y.atspi.Event.Window", "Activate" if active else "Deactivate", "", 0, 0, "s")
	dbus_w_str(&w, b.tree[0].name)
	a11y_event_end(&w)
}

// Starts an event signal, (siiva{sv}): its kind, two details and a value
// of type `sig`, which the caller writes before `a11y_event_end`.
@(private)
a11y_event :: proc(b: ^A11y_Backend, path, iface, member, kind: string, detail1, detail2: i32, sig: string) -> Dbus_Writer {
	w, _ := dbus_begin(&b.bus, .Signal, {path = path, interface = iface, member = member, signature = "siiva{sv}"})
	dbus_w_str(&w, kind)
	dbus_w_i32(&w, detail1)
	dbus_w_i32(&w, detail2)
	dbus_w_variant(&w, sig)
	return w
}

@(private)
a11y_event_end :: proc(w: ^Dbus_Writer) {
	dbus_w_array_end(w, dbus_w_array_begin(w, 8)) // no properties
	dbus_end(w)
}

@(private)
a11y_event_int :: proc(b: ^A11y_Backend, path, iface, member, kind: string, detail1: i32) {
	w := a11y_event(b, path, iface, member, kind, detail1, 0, "i")
	dbus_w_i32(&w, 0)
	a11y_event_end(&w)
}

@(private)
a11y_event_str :: proc(b: ^A11y_Backend, path, member, kind, value: string) {
	w := a11y_event(b, path, ATSPI_EVENT, member, kind, 0, 0, "s")
	dbus_w_str(&w, value)
	a11y_event_end(&w)
}

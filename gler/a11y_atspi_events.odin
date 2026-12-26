#+build linux:default
package gler

import "core:unicode/utf8"

// Events

// The events for what `changes` (a11y_diff of the published tree against
// `cur`, whose node indices are `cur_at`) say.
@(private)
a11y_events :: proc(ui: ^UI, cur: []Accessible, cur_at: []i32, changes: []A11y_Change) {
	b := &ui.a11y_backend
	prev := b.tree
	active := i32(-1) // the focused node, when the row in it changed
	gained := i32(-1) // the newly focused node: announced last, after the old one lost focus
	// Bounds change with every scroll and animation, and update no
	// client's cache: sent only to a listener that asked for them (as
	// at-spi2-core's bridge does; screen readers do not).
	bounds := a11y_wanted(b, "Object", "BoundsChanged")
	// New objects enter the clients' caches before their parents' children
	// events name them (clients that read the cache hold what they need;
	// the others ask).
	a11y_cache_added(ui, cur, changes)
	for ch in changes {
		a := &cur[ch.index]
		path := a11y_path(a.node)
		// (Screen readers do not follow the live attributes outside of web pages.)
		if live := a11y_live_change(prev, b.at, cur, ch); live != .Off do a11y_say(b, a11y_path(cur[0].node), a.name, live)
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
		// A label's text is its name: a change of it is an edit of its text.
		if .Name in ch.kinds && a.text_name && .Value not_in ch.kinds do a11y_text_events(b, p, a, path)
		if .Value in ch.kinds {
			if .Editable in a.states || a.role == .Combo_Box || a.text_name do a11y_text_events(b, p, a, path) // a combo box's text is its choice
			// Screen readers read a closed one's new choice only for this.
			if a.role == .Combo_Box && a.value != p.value && .Expanded not_in a.states && .Expanded not_in p.states do a11y_event_int(b, path, ATSPI_EVENT, "SelectionChanged", "", 0)
			if (a.role == .Slider || a.role in VALUE_ROLES) && a.range != p.range {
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
		if .Relations in ch.kinds && a.active != p.active && .Focused in a.states && .Focused in p.states do active = ch.index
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
		active = gained
	}
	// The row the user is on, once the focus is told.
	if active >= 0 do if row, there := a11y_index_of(cur, cur_at, cur[active].active); there {
		w := a11y_event(b, a11y_path(cur[active].node), ATSPI_EVENT, "ActiveDescendantChanged", "", 0, 0, "(so)")
		a11y_w_ref(&w, b.bus.name, a11y_path(cur[row].node))
		a11y_event_end(&w)
	}
	a11y_cache_removed(ui, cur, cur_at, changes)
}

// The cache's AddAccessible for every node `changes` say is new.
@(private)
a11y_cache_added :: proc(ui: ^UI, cur: []Accessible, changes: []A11y_Change) {
	b := &ui.a11y_backend
	// Where each is among its parent's children: counted as the tree goes
	// (the children are in tree order), only when something was added.
	index_in_parent: []i32
	for ch in changes do if .Added in ch.kinds {
		seen := make([]i32, len(cur), context.temp_allocator)
		at := make([]i32, len(cur), context.temp_allocator)
		for a, k in cur do if a.parent >= 0 {
			at[k] = seen[a.parent]
			seen[a.parent] += 1
		}
		index_in_parent = at
		break
	}
	for ch in changes do if .Added in ch.kinds {
		w, _ := dbus_begin(&b.bus, .Signal, {path = ATSPI_CACHE, interface = ATSPI_CACHE_IFACE, member = "AddAccessible", signature = "((so)(so)(so)iiassusau)"})
		a11y_w_item(ui, &w, cur, ch.index, index_in_parent[ch.index])
		dbus_end(&w)
	}
}

// The cache's RemoveAccessible for every node of the published tree that is
// not in `cur` any more (`cur_at`: where each of its nodes is).
@(private)
a11y_cache_removed :: proc(ui: ^UI, cur: []Accessible, cur_at: []i32, changes: []A11y_Change) {
	b := &ui.a11y_backend
	// A node that left shows as a Children change of its parent.
	left := len(cur) == 0 // (or, the window itself)
	for ch in changes do if .Children in ch.kinds {
		left = true
		break
	}
	if !left do return
	for a in b.tree {
		if _, there := a11y_index_of(cur, cur_at, a.node); there do continue
		w, _ := dbus_begin(&b.bus, .Signal, {path = ATSPI_CACHE, interface = ATSPI_CACHE_IFACE, member = "RemoveAccessible", signature = "(so)"})
		a11y_w_ref(&w, b.bus.name, a11y_path(a.node))
		dbus_end(&w)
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

// A text's edit as the text removed and inserted where they differ (in
// characters), then the caret and the selection.
@(private)
a11y_text_events :: proc(b: ^A11y_Backend, p, a: ^Accessible, path: string) {
	old, now := a11y_text_of(p), a11y_text_of(a)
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

// Announcement events (what `announce` says) for the window.
@(private)
a11y_announce_events :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	for a in a11y_take_announcements(ui) {
		a11y_say(b, a11y_path(b.tree[0].node) if len(b.tree) > 0 else ATSPI_ROOT, a.text, a.live)
	}
}

// An Announcement event of the window at `path`.
@(private = "file")
a11y_say :: proc(b: ^A11y_Backend, path, text: string, live: Live) {
	// The politeness is detail1 (AtspiLive: polite 1, assertive 2).
	w := a11y_event(b, path, ATSPI_EVENT, "Announcement", "", i32(live), 0, "s")
	dbus_w_str(&w, text)
	a11y_event_end(&w)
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

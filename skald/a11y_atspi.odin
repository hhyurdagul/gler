#+build linux
package skald

import "core:fmt"
import "core:math"
import "core:mem/virtual"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:unicode/utf8"

// The AT-SPI2 backend (a11y.odin): screen readers and other assistive
// technology on Linux talk to apps over the accessibility bus, a D-Bus bus
// of its own (dbus.odin is the client).
//
// The app connects once a window is open, or with SKALD_A11Y=1 or
// `Config.a11y_bus` (headless runs, tests; SKALD_A11Y=0 keeps it off): the session bus's org.a11y.Bus
// gives the accessibility bus's address (AT_SPI_BUS_ADDRESS overrides it, as
// for libatspi, and `Config.a11y_bus` that), then the app embeds its root under the registry's desktop
// as GTK and Qt do. Every step is a message and its reply, driven by
// `a11y_backend_poll`, so nothing blocks the UI thread; any failure leaves the
// backend off for good.
//
// Objects: the application root (/org/a11y/atspi/accessible/root) with the
// window as its only child, and one object per Accessible, named by its node
// handle (/org/a11y/atspi/accessible/INDEX_GEN). Requests are answered from
// the published tree, rebuilt when the UI changed since. Events come from
// `a11y_diff` against that tree after each update, but only while the
// registry knows of event listeners: without assistive technology the
// backend builds no tree until something asks.

@(private)
A11y_Backend :: struct {
	link:      A11y_Link,
	session:   Dbus_Conn, // only while asking for the accessibility bus
	bus:       Dbus_Conn,
	call:      u32,       // the connection step's call in flight
	listing:   u32,       // ...and the call for the registered event listeners
	listeners: [dynamic]A11y_Listener, // the events registered: no events without
	registry:  string,    // the registry's unique name (ui.allocator), from its first reply: only it is believed about listeners
	desktop:   [2]string, // the registry's desktop (bus name, path): the root's parent
	app_id:    i32,       // the registry's id for the app
	locale:    string,
	arena:     virtual.Arena, // the published tree
	tree:      []Accessible,
	at:        []i32, // tree index of each node, by node index (a11y_indices)
	built:     bool,
	frame:     u64, // the UI frame the tree is from
	focused:   u32,
	active:    bool, // the window has input focus, as last announced
	watcher:   ^A11y_Watcher,
}

// An event a listener registered with the registry, in the registry's form
// ("Object:StateChanged:Focused"), split at the first two colons: an empty
// or missing part takes any.
@(private)
A11y_Listener :: struct {
	bus:   string,    // the listener's bus name (ui.allocator)
	text:  string,    // the event (ui.allocator)
	event: [3]string, // its parts, slices of `text`
}

@(private)
A11y_Link :: enum u8 {
	Off,       // not tried yet
	Session,   // asking the session bus for the accessibility bus
	Bus,       // authenticating on the accessibility bus
	Embedding, // registering with the registry
	Ready,
	Disabled,  // not wanted, or failed: never tried again
}

@(private)
ATSPI_ROOT :: "/org/a11y/atspi/accessible/root"
@(private)
ATSPI_PATH :: "/org/a11y/atspi/accessible/"
@(private)
ATSPI_NULL :: "/org/a11y/atspi/null"
@(private)
ATSPI_EVENT :: "org.a11y.atspi.Event.Object"
@(private)
ATSPI_REGISTRY :: "org.a11y.atspi.Registry"
// The bus daemon: its name, and the sender of its signals.
@(private)
DBUS_BUS :: "org.freedesktop.DBus"

// Brings assistive technology up to date after an update.
@(private)
a11y_backend_sync :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	switch b.link {
	case .Off:
		a11y_start(ui)
	case .Ready:
		if len(b.listeners) == 0 do return
		a11y_refresh(ui)
		a11y_window_events(ui)
		if !dbus_flush(&b.bus) {
			a11y_stop(ui)
			return
		}
		a11y_watch_update(b)
	case .Session, .Bus, .Embedding, .Disabled:
	}
}

// Answers its requests; true when that made events for the app.
@(private)
a11y_backend_poll :: proc(ui: ^UI) -> bool {
	b := &ui.a11y_backend
	if b.link == .Off || b.link == .Disabled do return false
	// The watcher woke the main thread and waits until the socket was read.
	resume := b.watcher != nil && sync.atomic_exchange(&b.watcher.waiting, false)
	had := len(ui.events)
	#partial switch b.link {
	case .Session: a11y_poll_session(ui)
	case:          a11y_poll_bus(ui)
	}
	switch {
	case b.link == .Disabled: // stopped, with the watcher
	case b.session.state != .Closed && b.link != .Session:
		// The accessibility bus is open: the session bus's part is done. The
		// watcher may be polling its descriptor (whether we woke on its
		// word or not), so it stops before that closes and starts again on
		// the new connection: no thread polls a descriptor that is closed
		// (or taken by something else after).
		restart := b.watcher != nil
		a11y_watch_stop(ui)
		dbus_close(&b.session)
		if restart do a11y_watch_start(ui)
	case b.watcher != nil:
		// What it waits on first, then let it go on: it polls what is
		// current when it wakes.
		a11y_watch_update(b)
		if resume do sync.sema_post(&b.watcher.resume)
	}
	return len(ui.events) > had
}

@(private)
a11y_backend_destroy :: proc(ui: ^UI) {
	a11y_stop(ui)
}

// The connection to wait on and for what, for a windowless app's poll
// (control_io).
@(private)
a11y_backend_pollfd :: proc(ui: ^UI) -> (fd: posix.FD, events: posix.Poll_Event, ok: bool) {
	c := a11y_conn(&ui.a11y_backend)
	if c == nil do return
	events = {.IN}
	if len(c.outbuf) > 0 do events += {.OUT}
	return c.fd, events, true
}

@(private)
a11y_conn :: proc(b: ^A11y_Backend) -> ^Dbus_Conn {
	#partial switch b.link {
	case .Session:                 return &b.session
	case .Bus, .Embedding, .Ready: return &b.bus
	}
	return nil
}

@(private)
a11y_start :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	b.link = .Disabled
	switch os.get_env("SKALD_A11Y", context.temp_allocator) {
	case "0": return
	case "1":
	case:     if !window_is_open(ui) && ui.config.a11y_bus == "" do return
	}
	addr := ui.config.a11y_bus
	if addr == "" do addr = os.get_env("AT_SPI_BUS_ADDRESS", context.temp_allocator)
	if addr != "" {
		if !dbus_open(&b.bus, addr, ui.allocator) do return
		b.link = .Bus
	} else {
		session := os.get_env("DBUS_SESSION_BUS_ADDRESS", context.temp_allocator)
		if session == "" {
			dir := os.get_env("XDG_RUNTIME_DIR", context.temp_allocator)
			if dir == "" do return
			session = fmt.tprintf("unix:path=%s/bus", dir)
		}
		if !dbus_open(&b.session, session, ui.allocator) do return
		b.link = .Session
	}
	// The language: "en_US.UTF-8" -> "en_US".
	locale := "C"
	for name in ([3]string{"LC_ALL", "LC_MESSAGES", "LANG"}) {
		if v := os.get_env(name, context.temp_allocator); v != "" {
			locale = v
			break
		}
	}
	if end := strings.index_any(locale, ".@"); end > 0 do locale = locale[:end]
	b.locale = clone(locale, ui.allocator)
	if window_is_open(ui) do a11y_watch_start(ui)
}

// Turns the backend off for good.
@(private)
a11y_stop :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	a11y_watch_stop(ui)
	dbus_close(&b.session)
	dbus_close(&b.bus)
	virtual.arena_destroy(&b.arena)
	a11y_listeners_clear(ui)
	delete(b.listeners)
	delete(b.registry, ui.allocator)
	delete(b.desktop[0], ui.allocator)
	delete(b.desktop[1], ui.allocator)
	delete(b.locale, ui.allocator)
	b^ = {link = .Disabled}
}

// Asks the session bus where the accessibility bus is, then connects to it.
@(private)
a11y_poll_session :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	c := &b.session
	if !dbus_read(c) {
		a11y_stop(ui)
		return
	}
	m: Dbus_Message
	for dbus_next(c, &m) {
		if b.call == 0 || m.reply_serial != b.call do continue
		address := dbus_r_str(&m.body)
		if m.type != .Method_Return || m.signature != "s" || !dbus_open(&b.bus, address, ui.allocator) {
			a11y_stop(ui)
			return
		}
		// The session connection closes in `a11y_backend_poll`, once the
		// watcher is off it.
		b.call = 0
		b.link = .Bus
		return
	}
	if c.state == .Closed {
		a11y_stop(ui)
		return
	}
	if c.state == .Ready && b.call == 0 {
		w: Dbus_Writer
		w, b.call = dbus_begin(c, .Method_Call, {destination = "org.a11y.Bus", path = "/org/a11y/bus", interface = "org.a11y.Bus", member = "GetAddress"})
		dbus_end(&w)
	}
	if !dbus_flush(c) do a11y_stop(ui)
}

@(private)
a11y_poll_bus :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	c := &b.bus
	if !dbus_read(c) {
		a11y_stop(ui)
		return
	}
	m: Dbus_Message
	for b.link != .Disabled && dbus_next(c, &m) {
		switch m.type {
		case .Method_Call:                 a11y_call(ui, &m)
		case .Method_Return, .Error:       a11y_reply(ui, &m)
		case .Signal:                      a11y_signal(ui, &m)
		case .Invalid:
		}
		// Answers a peer asked for and does not read pile up: past the
		// ceiling the connection goes (dbus_flush says so).
		if len(c.outbuf) > DBUS_MAX_OUT && !dbus_flush(c) {
			a11y_stop(ui)
			return
		}
	}
	if b.link == .Disabled do return
	if c.state == .Closed {
		a11y_stop(ui)
		return
	}
	if b.link == .Bus && c.state == .Ready do a11y_embed(b)
	if !dbus_flush(c) do a11y_stop(ui)
}

// Registers the root under the registry's desktop, and asks for the event
// listeners (watching for new ones first, so none is missed).
@(private)
a11y_embed :: proc(b: ^A11y_Backend) {
	c := &b.bus
	w: Dbus_Writer
	w, b.call = dbus_begin(c, .Method_Call, {destination = ATSPI_REGISTRY, path = ATSPI_ROOT, interface = "org.a11y.atspi.Socket", member = "Embed", signature = "(so)"})
	a11y_w_ref(&w, c.name, ATSPI_ROOT)
	dbus_end(&w)
	// Only the registry's own signals, and the bus's news of clients leaving.
	rules := [3]string {
		fmt.tprintf("type='signal',sender='%s',interface='%s',member='EventListenerRegistered'", ATSPI_REGISTRY, ATSPI_REGISTRY),
		fmt.tprintf("type='signal',sender='%s',interface='%s',member='EventListenerDeregistered'", ATSPI_REGISTRY, ATSPI_REGISTRY),
		"type='signal',sender='" + DBUS_BUS + "',interface='" + DBUS_BUS + "',member='NameOwnerChanged'",
	}
	for rule in rules {
		w, _ = dbus_begin(c, .Method_Call, {destination = DBUS_BUS, path = "/org/freedesktop/DBus", interface = DBUS_BUS, member = "AddMatch", signature = "s", flags = DBUS_NO_REPLY_EXPECTED})
		dbus_w_str(&w, rule)
		dbus_end(&w)
	}
	w, b.listing = dbus_begin(c, .Method_Call, {destination = ATSPI_REGISTRY, path = "/org/a11y/atspi/registry", interface = ATSPI_REGISTRY, member = "GetRegisteredEvents"})
	dbus_end(&w)
	b.link = .Embedding
}

@(private)
a11y_reply :: proc(ui: ^UI, m: ^Dbus_Message) {
	b := &ui.a11y_backend
	switch {
	case b.call != 0 && m.reply_serial == b.call:
		b.call = 0
		dbus_r_align(&m.body, 8)
		name := dbus_r_str(&m.body)
		path := dbus_r_str(&m.body)
		if m.type != .Method_Return || m.signature != "(so)" || !m.body.ok {
			a11y_stop(ui)
			return
		}
		a11y_from_registry(b, m.sender, learn = true)
		b.desktop = {clone(name, ui.allocator), clone(path, ui.allocator)}
		b.link = .Ready
	case b.listing != 0 && m.reply_serial == b.listing:
		// a(ss): one entry per listener and event, its bus name first
		// (newer registries add fields).
		b.listing = 0
		if !a11y_from_registry(b, m.sender, learn = true) do return
		if m.type != .Method_Return || !strings.has_prefix(m.signature, "a(s") || dbus_sig_len(m.signature) != len(m.signature) do return
		elem := m.signature[1:]
		end := dbus_r_array(&m.body, 8)
		a11y_listeners_clear(ui)
		for m.body.ok && m.body.pos < end {
			dbus_r_align(&m.body, 8)
			bus := dbus_r_str(&m.body)
			rest := elem[2:len(elem) - 1]
			event := "" // any, when the entry does not say
			if strings.has_prefix(rest, "s") {
				event = dbus_r_str(&m.body)
				rest = rest[1:]
			}
			if m.body.ok do a11y_listener_add(ui, bus, event)
			for len(rest) > 0 && m.body.ok {
				n := dbus_sig_len(rest)
				dbus_r_skip(&m.body, rest[:n])
				rest = rest[n:]
			}
		}
	}
}

// Whether `sender` is the registry. Its unique name is that of whoever
// answers the first call we sent it (`learn`): a reply can only come from the
// peer that was called. Without that name nothing is believed.
@(private)
a11y_from_registry :: proc(b: ^A11y_Backend, sender: string, learn := false) -> bool {
	if b.registry == "" && learn && sender != "" do b.registry = clone(sender, b.bus.allocator)
	return b.registry != "" && sender == b.registry
}

// The news of event listeners: the registry's own (any other client of the
// bus could send the same signal, and would make the app build its tree for
// every frame), and the bus's of a client leaving. The registry deregisters
// every event of a listener (event "") when a client leaves, too.
@(private)
a11y_signal :: proc(ui: ^UI, m: ^Dbus_Message) {
	b := &ui.a11y_backend
	switch m.interface {
	case ATSPI_REGISTRY:
		if !a11y_from_registry(b, m.sender) || !strings.has_prefix(m.signature, "ss") do return
		bus := dbus_r_str(&m.body)
		event := dbus_r_str(&m.body)
		if !m.body.ok do return
		switch m.member {
		case "EventListenerRegistered":   a11y_listener_add(ui, bus, event)
		case "EventListenerDeregistered": a11y_listener_remove(ui, bus, event)
		}
	case DBUS_BUS:
		// NameOwnerChanged(name, old owner, new owner): a client that left
		// the bus takes its listeners with it.
		if m.sender != DBUS_BUS || m.member != "NameOwnerChanged" || m.signature != "sss" do return
		name := dbus_r_str(&m.body)
		dbus_r_str(&m.body)
		owner := dbus_r_str(&m.body)
		if m.body.ok && owner == "" && strings.has_prefix(name, ":") do a11y_listener_remove(ui, name, "")
	}
}

@(private)
a11y_listener_add :: proc(ui: ^UI, bus, event: string) {
	b := &ui.a11y_backend
	if b.listeners == nil do b.listeners = make([dynamic]A11y_Listener, ui.allocator)
	l := A11y_Listener{bus = clone(bus, ui.allocator), text = a11y_event_name(event, ui.allocator)}
	l.event = a11y_event_parts(l.text)
	append(&b.listeners, l)
}

// Drops `bus`'s events that `event` covers: all of them for event "", as
// the registry does.
@(private)
a11y_listener_remove :: proc(ui: ^UI, bus, event: string) {
	b := &ui.a11y_backend
	name := a11y_event_name(event, context.temp_allocator)
	gone := a11y_event_parts(name)
	for k := 0; k < len(b.listeners); {
		l := b.listeners[k]
		if l.bus != bus || !a11y_event_covers(gone, l.event) {
			k += 1
			continue
		}
		delete(l.bus, ui.allocator)
		delete(l.text, ui.allocator)
		ordered_remove(&b.listeners, k)
	}
}

@(private)
a11y_listeners_clear :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	for l in b.listeners {
		delete(l.bus, ui.allocator)
		delete(l.text, ui.allocator)
	}
	clear(&b.listeners)
}

// An event name in the registry's form: "object:bounds-changed" is
// "Object:BoundsChanged" (each part and each word after a '-' capitalized,
// the '-' dropped), as at-spi2-core's registry and bridge compare them.
@(private)
a11y_event_name :: proc(event: string, allocator := context.allocator) -> string {
	out := make([]u8, len(event), allocator)
	n := 0
	upper := true
	for ch in transmute([]u8)event {
		switch {
		case upper:
			out[n] = ch - 32 if ch >= 'a' && ch <= 'z' else ch
			n += 1
			upper = false
		case ch == '-':
			upper = true
		case ch == ':':
			out[n] = ch
			n += 1
			upper = true
		case:
			out[n] = ch
			n += 1
		}
	}
	return string(out[:n])
}

// The parts of an event name: class, type and detail (the detail keeps any
// further colons).
@(private)
a11y_event_parts :: proc(name: string) -> (parts: [3]string) {
	rest := name
	for k in 0 ..< 2 {
		c := strings.index_byte(rest, ':')
		if c < 0 {
			parts[k] = rest
			return
		}
		parts[k], rest = rest[:c], rest[c + 1:]
	}
	parts[2] = rest
	return
}

// Event `pattern` takes every event `event` is (its parts up to the first
// empty one are the same), as at-spi2-core's spi_event_is_subtype.
@(private)
a11y_event_covers :: proc(pattern, event: [3]string) -> bool {
	for p, k in pattern {
		if p == "" do return true
		if event[k] != p do return false
	}
	return true
}

// Some listener takes events of `class` and `type` ("Object",
// "BoundsChanged"): the bridges send an event that updates no client's cache
// only then.
@(private)
a11y_wanted :: proc(b: ^A11y_Backend, class, type: string) -> bool {
	for l in b.listeners do if a11y_event_covers(l.event, {class, type, ""}) do return true
	return false
}

// Publishes the tree when the UI changed since it was built, raising the
// events for the difference while someone listens.
@(private)
a11y_refresh :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	if b.built && b.frame == ui.frame && b.focused == ui.focused do return
	cur := accessibility_tree(ui)
	if b.built && len(b.listeners) > 0 && b.link == .Ready do a11y_events(ui, cur)
	// Kept in an arena of its own: the tree's strings point into node data
	// and temp memory.
	virtual.arena_free_all(&b.arena)
	al := virtual.arena_allocator(&b.arena)
	b.tree = make([]Accessible, len(cur), al)
	b.at = a11y_indices(cur, al)
	kids := make([]i32, max(len(cur) - 1, 0), al) // every node but the window is a child once
	for a, k in cur {
		t := a
		t.name = clone(a.name, al)
		t.description = clone(a.description, al)
		t.value = clone(a.value, al)
		t.children = kids[:len(a.children)]
		copy(t.children, a.children)
		kids = kids[len(a.children):]
		b.tree[k] = t
	}
	b.built, b.frame, b.focused = true, ui.frame, ui.focused
}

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

// Requests

@(private)
A11y_Iface :: enum u8 {
	Accessible,
	Application,
	Component,
	Action,
	Value,
	Text,
	Editable_Text,
}

@(private)
ATSPI_IFACES := [A11y_Iface]string {
	.Accessible    = "org.a11y.atspi.Accessible",
	.Application   = "org.a11y.atspi.Application",
	.Component     = "org.a11y.atspi.Component",
	.Action        = "org.a11y.atspi.Action",
	.Value         = "org.a11y.atspi.Value",
	.Text          = "org.a11y.atspi.Text",
	.Editable_Text = "org.a11y.atspi.EditableText",
}

@(private)
ATSPI_PROPS := [A11y_Iface][]string {
	.Accessible    = {"Name", "Description", "Parent", "ChildCount", "Locale", "AccessibleId", "HelpText"},
	.Application   = {"ToolkitName", "Version", "AtspiVersion", "Id"},
	.Component     = {},
	.Action        = {"NActions"},
	.Value         = {"MinimumValue", "MaximumValue", "MinimumIncrement", "CurrentValue", "Text"},
	.Text          = {"CharacterCount", "CaretOffset"},
	.Editable_Text = {},
}

// AT-SPI role numbers (AtspiRole) and names.
@(private)
ATSPI_ROLES := [Role]u32 {
	.Window       = 23, // frame
	.Group        = 39, // panel
	.Label        = 29,
	.Button       = 43, // push button
	.Text_Field   = 79, // entry
	.Text_Area    = 61, // text
	.Check_Box    = 7,
	.Switch       = 62, // toggle button
	.Radio_Group  = 39, // panel
	.Radio_Button = 44,
	.Combo_Box    = 11,
	.Option       = 32, // list item
	.Tab_List     = 38, // page tab list
	.Tab          = 37, // page tab
	.Tab_Panel    = 39, // panel
	.Dialog       = 16,
	.List         = 31,
	.List_Item    = 32,
	.Image        = 27,
	.Slider       = 51,
	.Tooltip      = 64,
	.Link         = 88,
	.List_Box     = 98,
	.Menu         = 33,
	.Menu_Item    = 35,
	.Separator    = 50,
	.Password_Text = 40,
}

@(private)
ATSPI_ROLE_NAMES := [Role]string {
	.Window       = "frame",
	.Group        = "panel",
	.Label        = "label",
	.Button       = "push button",
	.Text_Field   = "entry",
	.Text_Area    = "text",
	.Check_Box    = "check box",
	.Switch       = "toggle button",
	.Radio_Group  = "panel",
	.Radio_Button = "radio button",
	.Combo_Box    = "combo box",
	.Option       = "list item",
	.Tab_List     = "page tab list",
	.Tab          = "page tab",
	.Tab_Panel    = "panel",
	.Dialog       = "dialog",
	.List         = "list",
	.List_Item    = "list item",
	.Image        = "image",
	.Slider       = "slider",
	.Tooltip      = "tool tip",
	.Link         = "link",
	.List_Box     = "list box",
	.Menu         = "menu",
	.Menu_Item    = "menu item",
	.Separator    = "separator",
	.Password_Text = "password text",
}

@(private)
ATSPI_APPLICATION_ROLE :: 75

// AtspiStateType bits.
@(private)
Atspi_State :: enum u8 {
	Active      = 1,
	Checked     = 4,
	Collapsed   = 5,
	Editable    = 7,
	Enabled     = 8,
	Expandable  = 9,
	Expanded    = 10,
	Focusable   = 11,
	Focused     = 12,
	Has_Tooltip = 13,
	Horizontal  = 14,
	Modal       = 16,
	Multi_Line  = 17,
	Selectable  = 22,
	Selected    = 23,
	Sensitive   = 24,
	Showing     = 25,
	Single_Line = 26,
	Visible     = 30,
	Checkable   = 41,
	Read_Only   = 43,
}

// Their names, as StateChanged events give them.
@(private)
ATSPI_STATE_NAMES := #sparse[Atspi_State]string {
	.Active      = "active",
	.Checked     = "checked",
	.Collapsed   = "collapsed",
	.Editable    = "editable",
	.Enabled     = "enabled",
	.Expandable  = "expandable",
	.Expanded    = "expanded",
	.Focusable   = "focusable",
	.Focused     = "focused",
	.Has_Tooltip = "has-tooltip",
	.Horizontal  = "horizontal",
	.Modal       = "modal",
	.Multi_Line  = "multi-line",
	.Selectable  = "selectable",
	.Selected    = "selected",
	.Sensitive   = "sensitive",
	.Showing     = "showing",
	.Single_Line = "single-line",
	.Visible     = "visible",
	.Checkable   = "checkable",
	.Read_Only   = "read-only",
}

// AtspiRelationType values.
@(private)
ATSPI_RELATION_LABEL_FOR :: 1
@(private)
ATSPI_RELATION_LABELLED_BY :: 2

@(private)
A11y_Result :: enum u8 {
	Done,
	Unknown_Method,
	Invalid_Args,
}

// The window as the root's only child.
@(private)
ATSPI_ROOT_CHILDREN := [1]i32{0}

// Answers a method call on one of our objects (tree index; -1: the root).
@(private)
a11y_call :: proc(ui: ^UI, m: ^Dbus_Message) {
	b := &ui.a11y_backend
	// Clients ask for a cache of the whole tree first; the app keeps none
	// (an empty one), so they ask for each object as they go.
	if m.path == "/org/a11y/atspi/cache" && m.member == "GetItems" {
		w := a11y_ret(b, m, "a((so)(so)(so)iiassusau)")
		dbus_w_array_end(&w, dbus_w_array_begin(&w, 8))
		a11y_ret_end(&w, m)
		return
	}
	k, found := a11y_object(ui, m.path)
	if !found {
		a11y_error(b, m, "org.freedesktop.DBus.Error.UnknownObject", fmt.tprintf("no object %s", m.path))
		return
	}
	switch a11y_dispatch(ui, k, m) {
	case .Done:
	case .Unknown_Method:
		a11y_error(b, m, "org.freedesktop.DBus.Error.UnknownMethod", fmt.tprintf("no method %s.%s(%s) on %s", m.interface, m.member, m.signature, m.path))
	case .Invalid_Args:
		a11y_error(b, m, "org.freedesktop.DBus.Error.InvalidArgs", fmt.tprintf("invalid arguments to %s.%s", m.interface, m.member))
	}
}

// The tree index of the object at `path` in a fresh tree (-1: the root).
@(private)
a11y_object :: proc(ui: ^UI, path: string) -> (i32, bool) {
	b := &ui.a11y_backend
	if path == ATSPI_ROOT {
		a11y_refresh(ui)
		return -1, true
	}
	if !strings.has_prefix(path, ATSPI_PATH) do return 0, false
	tail := path[len(ATSPI_PATH):]
	sep := strings.index_byte(tail, '_')
	if sep < 0 do return 0, false
	index, ok1 := strconv.parse_u64_of_base(tail[:sep], 10)
	gen, ok2 := strconv.parse_u64_of_base(tail[sep + 1:], 10)
	if !ok1 || !ok2 || index > u64(max(u32)) || gen > u64(max(u32)) do return 0, false
	node := Node{u32(index), u32(gen)}
	if !valid(ui, node) do return 0, false
	a11y_refresh(ui)
	return a11y_index_of(b.tree, b.at, node)
}

@(private)
a11y_path :: proc(node: Node) -> string {
	return fmt.tprintf("%s%d_%d", ATSPI_PATH, node.index, node.gen)
}

@(private)
a11y_ifaces :: proc(ui: ^UI, k: i32) -> bit_set[A11y_Iface] {
	if k < 0 do return {.Accessible, .Application}
	a := &ui.a11y_backend.tree[k]
	out: bit_set[A11y_Iface] = {.Accessible, .Component}
	if a11y_actions(ui, a.node.index) != {} do out += {.Action}
	if a.role == .Slider do out += {.Value}
	if a.role == .Label || a.role == .Combo_Box || .Editable in a.states do out += {.Text}
	if .Editable in a.states && .Read_Only not_in a.states do out += {.Editable_Text}
	return out
}

@(private)
a11y_dispatch :: proc(ui: ^UI, k: i32, m: ^Dbus_Message) -> A11y_Result {
	b := &ui.a11y_backend
	ifaces := a11y_ifaces(ui, k)
	switch m.interface {
	case "org.freedesktop.DBus.Properties":
		return a11y_properties(ui, k, m, ifaces)
	case "org.freedesktop.DBus.Introspectable":
		if m.member != "Introspect" do return .Unknown_Method
		a11y_ret_str(b, m, a11y_introspect(ifaces))
		return .Done
	case "org.freedesktop.DBus.Peer":
		if m.member != "Ping" do return .Unknown_Method
		w := a11y_ret(b, m, "")
		a11y_ret_end(&w, m)
		return .Done
	case "":
		// The member alone names the method.
		for f in ifaces {
			if r := a11y_method(ui, k, f, m); r != .Unknown_Method do return r
		}
		return .Unknown_Method
	}
	for f in ifaces do if ATSPI_IFACES[f] == m.interface do return a11y_method(ui, k, f, m)
	return .Unknown_Method
}

@(private, optimization_mode = "favor_size")
a11y_method :: proc(ui: ^UI, k: i32, f: A11y_Iface, m: ^Dbus_Message) -> A11y_Result {
	switch f {
	case .Accessible:    return a11y_accessible(ui, k, m)
	case .Application:   return a11y_application(ui, m)
	case .Component:     return a11y_component(ui, k, m)
	case .Action:        return a11y_action(ui, k, m)
	case .Value:         return .Unknown_Method // properties only
	case .Text:          return a11y_text(ui, k, m)
	case .Editable_Text: return a11y_editable_text(ui, k, m)
	}
	return .Unknown_Method
}

@(private)
a11y_accessible :: proc(ui: ^UI, k: i32, m: ^Dbus_Message) -> A11y_Result {
	b := &ui.a11y_backend
	kids := ATSPI_ROOT_CHILDREN[:] if k < 0 else b.tree[k].children
	switch m.member {
	case "GetChildAtIndex":
		if m.signature != "i" do return .Invalid_Args
		n := dbus_r_i32(&m.body)
		if !m.body.ok do return .Invalid_Args
		w := a11y_ret(b, m, "(so)")
		if n >= 0 && int(n) < len(kids) {
			a11y_w_obj(b, &w, kids[n])
		} else {
			a11y_w_ref(&w, "", ATSPI_NULL)
		}
		a11y_ret_end(&w, m)
	case "GetChildren":
		w := a11y_ret(b, m, "a(so)")
		mark := dbus_w_array_begin(&w, 8)
		for kid in kids do a11y_w_obj(b, &w, kid)
		dbus_w_array_end(&w, mark)
		a11y_ret_end(&w, m)
	case "GetIndexInParent":
		index := -1
		if k == 0 do index = 0
		if k > 0 {
			for kid, j in b.tree[b.tree[k].parent].children do if kid == k do index = j
		}
		a11y_ret_i32(b, m, i32(index))
	case "GetRelationSet":
		// The node that names it (set_labelled_by), and those it names.
		w := a11y_ret(b, m, "a(ua(so))")
		mark := dbus_w_array_begin(&w, 8)
		if k >= 0 {
			a := &b.tree[k]
			if l, ok := a11y_index_of(b.tree, b.at, a.labelled_by); ok {
				dbus_w_struct(&w)
				dbus_w_u32(&w, ATSPI_RELATION_LABELLED_BY)
				one := dbus_w_array_begin(&w, 8)
				a11y_w_obj(b, &w, l)
				dbus_w_array_end(&w, one)
			}
			targets: Maybe([2]int)
			for o, j in b.tree do if o.labelled_by == a.node {
				if targets == nil {
					dbus_w_struct(&w)
					dbus_w_u32(&w, ATSPI_RELATION_LABEL_FOR)
					targets = dbus_w_array_begin(&w, 8)
				}
				a11y_w_obj(b, &w, i32(j))
			}
			if t, ok := targets.?; ok do dbus_w_array_end(&w, t)
		}
		dbus_w_array_end(&w, mark)
		a11y_ret_end(&w, m)
	case "GetRole":
		a11y_ret_u32(b, m, ATSPI_APPLICATION_ROLE if k < 0 else ATSPI_ROLES[b.tree[k].role])
	case "GetRoleName", "GetLocalizedRoleName":
		a11y_ret_str(b, m, "application" if k < 0 else ATSPI_ROLE_NAMES[b.tree[k].role])
	case "GetState":
		states := a11y_states(ui, k)
		w := a11y_ret(b, m, "au")
		mark := dbus_w_array_begin(&w, 4)
		dbus_w_u32(&w, u32(states))
		dbus_w_u32(&w, u32(states >> 32))
		dbus_w_array_end(&w, mark)
		a11y_ret_end(&w, m)
	case "GetAttributes":
		w := a11y_ret(b, m, "a{ss}")
		mark := dbus_w_array_begin(&w, 8)
		dbus_w_struct(&w)
		dbus_w_str(&w, "toolkit")
		dbus_w_str(&w, "Skald")
		if id := a11y_id(ui, k); id != "" {
			dbus_w_struct(&w)
			dbus_w_str(&w, "id")
			dbus_w_str(&w, id)
		}
		dbus_w_array_end(&w, mark)
		a11y_ret_end(&w, m)
	case "GetApplication":
		w := a11y_ret(b, m, "(so)")
		a11y_w_obj(b, &w, -1)
		a11y_ret_end(&w, m)
	case "GetInterfaces":
		w := a11y_ret(b, m, "as")
		mark := dbus_w_array_begin(&w, 4)
		for f in a11y_ifaces(ui, k) do dbus_w_str(&w, ATSPI_IFACES[f])
		dbus_w_array_end(&w, mark)
		a11y_ret_end(&w, m)
	case:
		return .Unknown_Method
	}
	return .Done
}

@(private)
a11y_application :: proc(ui: ^UI, m: ^Dbus_Message) -> A11y_Result {
	if m.member != "GetLocale" do return .Unknown_Method
	if m.signature != "u" do return .Invalid_Args
	a11y_ret_str(&ui.a11y_backend, m, ui.a11y_backend.locale)
	return .Done
}

@(private)
a11y_component :: proc(ui: ^UI, k: i32, m: ^Dbus_Message) -> A11y_Result {
	b := &ui.a11y_backend
	a := &b.tree[k]
	r := &m.body
	switch m.member {
	case "Contains", "GetAccessibleAtPoint":
		if m.signature != "iiu" do return .Invalid_Args
		x, y := f32(dbus_r_i32(r)), f32(dbus_r_i32(r))
		shift := a11y_shift(ui, k, dbus_r_u32(r))
		if !r.ok do return .Invalid_Args
		p := [2]f32{x - shift.x, y - shift.y} // window coordinates
		if m.member == "Contains" {
			a11y_ret_bool(b, m, a11y_inside(a.bounds, p))
			return .Done
		}
		// The topmost child there.
		hit := i32(-1)
		#reverse for kid in a.children {
			if a11y_inside(b.tree[kid].bounds, p) {
				hit = kid
				break
			}
		}
		w := a11y_ret(b, m, "(so)")
		if hit >= 0 {
			a11y_w_obj(b, &w, hit)
		} else {
			a11y_w_ref(&w, "", ATSPI_NULL)
		}
		a11y_ret_end(&w, m)
	case "GetExtents":
		if m.signature != "u" do return .Invalid_Args
		shift := a11y_shift(ui, k, dbus_r_u32(r))
		if !r.ok do return .Invalid_Args
		w := a11y_ret(b, m, "(iiii)")
		a11y_w_rect(&w, a.bounds, shift)
		a11y_ret_end(&w, m)
	case "GetPosition":
		if m.signature != "u" do return .Invalid_Args
		shift := a11y_shift(ui, k, dbus_r_u32(r))
		if !r.ok do return .Invalid_Args
		w := a11y_ret(b, m, "ii")
		dbus_w_i32(&w, i32(math.round(a.bounds.x + shift.x)))
		dbus_w_i32(&w, i32(math.round(a.bounds.y + shift.y)))
		a11y_ret_end(&w, m)
	case "GetSize":
		w := a11y_ret(b, m, "ii")
		dbus_w_i32(&w, i32(math.round(a.bounds.w)))
		dbus_w_i32(&w, i32(math.round(a.bounds.h)))
		a11y_ret_end(&w, m)
	case "GetLayer":
		layer: u32 = 3 // widget
		#partial switch a.role {
		case .Window:           layer = 7
		case .Tooltip, .Option, .Menu, .Menu_Item: layer = 5 // popup
		}
		a11y_ret_u32(b, m, layer)
	case "GetMDIZOrder":
		w := a11y_ret(b, m, "n")
		dbus_w_i16(&w, 0)
		a11y_ret_end(&w, m)
	case "GetAlpha":
		w := a11y_ret(b, m, "d")
		dbus_w_f64(&w, 1)
		a11y_ret_end(&w, m)
	case "GrabFocus":
		a11y_ret_bool(b, m, a11y_act(ui, a.node, .Focus))
	case "SetExtents", "SetPosition", "SetSize", "ScrollTo", "ScrollToPoint":
		a11y_ret_bool(b, m, false)
	case:
		return .Unknown_Method
	}
	return .Done
}

// Action names: what Activate does depends on the role.
@(private)
a11y_action_name :: proc(role: Role, action: A11y_Action) -> string {
	switch action {
	case .Activate:
		#partial switch role {
		case .Check_Box, .Switch:          return "toggle"
		case .Radio_Button, .Tab, .Option: return "select"
		case .Combo_Box:                   return "press"
		}
		return "click"
	case .Focus:     return "focus"
	case .Increment: return "increment"
	case .Decrement: return "decrement"
	case .Expand:    return "expand"
	case .Collapse:  return "collapse"
	}
	return ""
}

@(private)
ATSPI_ACTION_DESCRIPTIONS := [A11y_Action]string {
	.Activate  = "Activates it as a click would",
	.Focus     = "Gives it keyboard focus",
	.Increment = "Increases the value by one step",
	.Decrement = "Decreases the value by one step",
	.Expand    = "Opens its list",
	.Collapse  = "Closes its list",
}

@(private)
a11y_action :: proc(ui: ^UI, k: i32, m: ^Dbus_Message) -> A11y_Result {
	b := &ui.a11y_backend
	a := &b.tree[k]
	// The node's own action first (clients take action 0 as the default),
	// focusing last.
	actions := a11y_actions(ui, a.node.index)
	list := make([dynamic]A11y_Action, context.temp_allocator)
	for action in actions - {.Focus} do append(&list, action)
	if .Focus in actions do append(&list, A11y_Action.Focus)
	switch m.member {
	case "GetName", "GetLocalizedName", "GetDescription", "GetKeyBinding", "DoAction":
		if m.signature != "i" do return .Invalid_Args
		n := int(dbus_r_i32(&m.body))
		if !m.body.ok do return .Invalid_Args
		if n < 0 || n >= len(list) {
			if m.member == "DoAction" {
				a11y_ret_bool(b, m, false)
			} else {
				a11y_ret_str(b, m, "")
			}
			return .Done
		}
		switch m.member {
		case "DoAction":       a11y_ret_bool(b, m, a11y_act(ui, a.node, list[n]))
		case "GetDescription": a11y_ret_str(b, m, ATSPI_ACTION_DESCRIPTIONS[list[n]])
		case "GetKeyBinding":  a11y_ret_str(b, m, "")
		case:                  a11y_ret_str(b, m, a11y_action_name(a.role, list[n]))
		}
	case "GetActions":
		w := a11y_ret(b, m, "a(sss)")
		mark := dbus_w_array_begin(&w, 8)
		for action in list {
			dbus_w_struct(&w)
			dbus_w_str(&w, a11y_action_name(a.role, action))
			dbus_w_str(&w, ATSPI_ACTION_DESCRIPTIONS[action])
			dbus_w_str(&w, "")
		}
		dbus_w_array_end(&w, mark)
		a11y_ret_end(&w, m)
	case:
		return .Unknown_Method
	}
	return .Done
}

// Does an action, then brings the UI and the tree up to date, so the reply
// and later requests see its effect (and listeners get its events first).
@(private)
a11y_act :: proc(ui: ^UI, node: Node, action: A11y_Action) -> bool {
	if !a11y_do(ui, node, action) do return false
	a11y_after(ui)
	return true
}

@(private)
a11y_after :: proc(ui: ^UI) {
	update(ui)
	a11y_refresh(ui)
}

// A text's characters: a field's value, a combo box's choice, a label's name.
@(private)
a11y_text_of :: proc(a: ^Accessible) -> string {
	return a.value if .Editable in a.states || a.role == .Combo_Box else a.name
}

@(private)
a11y_text :: proc(ui: ^UI, k: i32, m: ^Dbus_Message) -> A11y_Result {
	b := &ui.a11y_backend
	a := &b.tree[k]
	r := &m.body
	text := a11y_text_of(a)
	count := i32(utf8.rune_count_in_string(text))
	switch m.member {
	case "GetText":
		if m.signature != "ii" do return .Invalid_Args
		start, end := dbus_r_i32(r), dbus_r_i32(r)
		if !r.ok do return .Invalid_Args
		if end < 0 || end > count do end = count
		start = clamp(start, 0, end)
		a11y_ret_str(b, m, text[rune_offset(text, int(start)):rune_offset(text, int(end))])
	case "GetCaretOffset":
		a11y_ret_i32(b, m, a11y_chars(text, int(a.caret)))
	case "GetCharacterAtOffset":
		if m.signature != "i" do return .Invalid_Args
		n := dbus_r_i32(r)
		if !r.ok do return .Invalid_Args
		ch: rune
		if n >= 0 && n < count do ch, _ = utf8.decode_rune_in_string(text[rune_offset(text, int(n)):])
		a11y_ret_i32(b, m, i32(ch))
	case "GetNSelections":
		a11y_ret_i32(b, m, 1 if a.caret != a.anchor else 0)
	case "GetSelection":
		if m.signature != "i" do return .Invalid_Args
		start, end: i32
		index := dbus_r_i32(r)
		if !r.ok do return .Invalid_Args
		if index == 0 && a.caret != a.anchor {
			start, end = a11y_chars(text, int(min(a.caret, a.anchor))), a11y_chars(text, int(max(a.caret, a.anchor)))
		}
		w := a11y_ret(b, m, "ii")
		dbus_w_i32(&w, start)
		dbus_w_i32(&w, end)
		a11y_ret_end(&w, m)
	case "GetStringAtOffset", "GetTextAtOffset", "GetTextBeforeOffset", "GetTextAfterOffset":
		if m.signature != "iu" do return .Invalid_Args
		offset, kind := dbus_r_i32(r), dbus_r_u32(r)
		if !r.ok do return .Invalid_Args
		// GetStringAtOffset: granularity char, word, sentence, line,
		// paragraph; the older calls: boundary char, word start/end,
		// sentence start/end, line start/end. A line is a laid-out line (a
		// textarea wraps); sentences and paragraphs go by line breaks.
		unit := A11y_Text_Unit.Char
		if m.member == "GetStringAtOffset" {
			switch kind {
			case 1:    unit = .Word
			case 2, 4: unit = .Paragraph
			case 3:    unit = .Line
			}
		} else {
			switch kind {
			case 1, 2: unit = .Word
			case 3, 4: unit = .Paragraph
			case 5, 6: unit = .Line
			}
		}
		runes := utf8.string_to_runes(text, context.temp_allocator)
		lines := a11y_visual_lines(ui, a, text) if unit == .Line else nil
		start, end := a11y_segment(runes, offset, unit, lines)
		switch m.member {
		case "GetTextBeforeOffset":
			if start > 0 {
				start, end = a11y_segment(runes, start - 1, unit, lines)
			} else {
				start, end = 0, 0
			}
		case "GetTextAfterOffset":
			if end < count {
				start, end = a11y_segment(runes, end, unit, lines)
			} else {
				start, end = count, count
			}
		}
		w := a11y_ret(b, m, "sii")
		dbus_w_str(&w, text[rune_offset(text, int(start)):rune_offset(text, int(end))])
		dbus_w_i32(&w, start)
		dbus_w_i32(&w, end)
		a11y_ret_end(&w, m)
	case "GetAttributes", "GetAttributeRun":
		if m.signature != "i" && m.signature != "ib" do return .Invalid_Args
		w := a11y_ret(b, m, "a{ss}ii")
		dbus_w_array_end(&w, dbus_w_array_begin(&w, 8))
		dbus_w_i32(&w, 0)
		dbus_w_i32(&w, count)
		a11y_ret_end(&w, m)
	case "GetDefaultAttributes", "GetDefaultAttributeSet":
		w := a11y_ret(b, m, "a{ss}")
		dbus_w_array_end(&w, dbus_w_array_begin(&w, 8))
		a11y_ret_end(&w, m)
	case "GetCharacterExtents", "GetRangeExtents":
		// The field's box: Skald does not expose glyph positions.
		coord: u32
		switch m.signature {
		case "iu":  dbus_r_i32(r); coord = dbus_r_u32(r)
		case "iiu": dbus_r_i32(r); dbus_r_i32(r); coord = dbus_r_u32(r)
		case:       return .Invalid_Args
		}
		if !r.ok do return .Invalid_Args
		shift := a11y_shift(ui, k, coord)
		w := a11y_ret(b, m, "iiii")
		dbus_w_i32(&w, i32(math.round(a.bounds.x + shift.x)))
		dbus_w_i32(&w, i32(math.round(a.bounds.y + shift.y)))
		dbus_w_i32(&w, i32(math.round(a.bounds.w)))
		dbus_w_i32(&w, i32(math.round(a.bounds.h)))
		a11y_ret_end(&w, m)
	case "GetOffsetAtPoint":
		a11y_ret_i32(b, m, -1)
	case "SetCaretOffset", "AddSelection", "RemoveSelection", "SetSelection":
		a11y_ret_bool(b, m, false)
	case:
		return .Unknown_Method
	}
	return .Done
}

@(private)
A11y_Text_Unit :: enum u8 {
	Char,
	Word,
	Line,      // a laid-out line where the node's lines are known (a11y_visual_lines), else as Paragraph
	Paragraph, // up to and with a line break
}

// Where each laid-out line of a textarea starts in `text` (its value as
// published), in characters, the first at 0; nil for other nodes, or when
// the value changed since it was published. The lines are of what shows (an
// IME composition in it): their starts map back into the value.
@(private)
a11y_visual_lines :: proc(ui: ^UI, a: ^Accessible, text: string) -> []i32 {
	if !valid(ui, a.node) do return nil
	i := a.node.index
	if ui.nodes[i].kind != .Textarea || ui.nodes[i].text != text do return nil
	lines := node_lines(ui, i)
	if len(lines) == 0 do return nil
	out := make([dynamic]i32, 0, len(lines), context.temp_allocator)
	for l in lines {
		at := a11y_chars(text, value_offset(ui, i, int(l.start)))
		if len(out) == 0 do at = 0
		if len(out) > 0 && at <= out[len(out) - 1] do continue // inside the composition: one line
		append(&out, at)
	}
	return out[:]
}

// The character range of the unit around `offset`; `lines` are where the
// laid-out lines start (Line), nil to go by line breaks.
@(private)
a11y_segment :: proc(runes: []rune, offset: i32, unit: A11y_Text_Unit, lines: []i32 = nil) -> (start, end: i32) {
	n := i32(len(runes))
	at := clamp(offset, 0, n)
	switch unit {
	case .Char:
		return at, min(at + 1, n)
	case .Word:
		space :: proc(r: rune) -> bool {return r == ' ' || r == '\t' || r == '\n'}
		start, end = at, at
		// A word is its characters and the spaces after it: from inside a run
		// of spaces, back over it first, to the word it follows.
		if at < n && space(runes[at]) do for start > 0 && space(runes[start - 1]) do start -= 1
		for start > 0 && !space(runes[start - 1]) do start -= 1
		for end < n && !space(runes[end]) do end += 1
		for end < n && space(runes[end]) do end += 1 // with the spaces after it
	case .Line, .Paragraph:
		if unit == .Line && len(lines) > 0 {
			// The laid-out line holding `at` (the last at the text's end), to
			// the next one's start: with the spaces or the break it ends in.
			k := 0
			for s, j in lines do if s <= at do k = j
			return lines[k], (lines[k + 1] if k + 1 < len(lines) else n)
		}
		start, end = at, at
		for start > 0 && runes[start - 1] != '\n' do start -= 1
		for end < n && runes[end] != '\n' do end += 1
		if end < n do end += 1
	}
	return
}

@(private)
a11y_editable_text :: proc(ui: ^UI, k: i32, m: ^Dbus_Message) -> A11y_Result {
	b := &ui.a11y_backend
	a := &b.tree[k]
	r := &m.body
	text := a.value
	count := i32(utf8.rune_count_in_string(text))
	next: string
	caret := -1 // where the caret goes, in `next`
	switch m.member {
	case "SetTextContents":
		if m.signature != "s" do return .Invalid_Args
		next = dbus_r_str(r)
	case "InsertText":
		if m.signature != "isi" do return .Invalid_Args
		at := clamp(dbus_r_i32(r), 0, count)
		added := dbus_r_str(r)
		// Characters, as libatspi has it (a length from a byte count, which is
		// never less, inserts all of the text).
		length := int(dbus_r_i32(r))
		if length >= 0 && length < utf8.rune_count_in_string(added) do added = added[:rune_offset(added, length)]
		cut := rune_offset(text, int(at))
		next = strings.concatenate({text[:cut], added, text[cut:]}, context.temp_allocator)
		caret = cut + len(added)
	case "DeleteText":
		if m.signature != "ii" do return .Invalid_Args
		start, end := dbus_r_i32(r), dbus_r_i32(r)
		end = clamp(end, 0, count)
		start = clamp(start, 0, end)
		caret = rune_offset(text, int(start))
		next = strings.concatenate({text[:caret], text[rune_offset(text, int(end)):]}, context.temp_allocator)
	case "CopyText", "CutText", "PasteText":
		a11y_ret_bool(b, m, false)
		return .Done
	case:
		return .Unknown_Method
	}
	if !r.ok do return .Invalid_Args
	done := a11y_set_text(ui, a.node, next, caret)
	if done do a11y_after(ui)
	a11y_ret_bool(b, m, done)
	return .Done
}

// org.freedesktop.DBus.Properties: Get, GetAll and Set.
@(private)
a11y_properties :: proc(ui: ^UI, k: i32, m: ^Dbus_Message, ifaces: bit_set[A11y_Iface]) -> A11y_Result {
	b := &ui.a11y_backend
	r := &m.body
	iface := dbus_r_str(r)
	f: A11y_Iface
	found := false
	for g in ifaces do if ATSPI_IFACES[g] == iface {
		f, found = g, true
	}
	switch m.member {
	case "Get":
		if m.signature != "ss" do return .Invalid_Args
		name := dbus_r_str(r)
		if !r.ok || (iface != "" && !found) do return .Invalid_Args
		w := a11y_ret(b, m, "v")
		// An empty interface name asks every interface of the object.
		ok := false
		for g in ifaces {
			if iface != "" && g != f do continue
			if a11y_property(ui, k, g, name, &w) {
				ok = true
				break
			}
		}
		if !ok {
			dbus_cancel(&w)
			return .Invalid_Args
		}
		a11y_ret_end(&w, m)
	case "GetAll":
		if m.signature != "s" || !r.ok do return .Invalid_Args
		w := a11y_ret(b, m, "a{sv}")
		mark := dbus_w_array_begin(&w, 8)
		for g in ifaces {
			if iface != "" && (!found || g != f) do continue
			for name in ATSPI_PROPS[g] {
				dbus_w_struct(&w)
				dbus_w_str(&w, name)
				a11y_property(ui, k, g, name, &w)
			}
		}
		dbus_w_array_end(&w, mark)
		a11y_ret_end(&w, m)
	case "Set":
		if m.signature != "ssv" do return .Invalid_Args
		name := dbus_r_str(r)
		value := dbus_r_number(r, dbus_r_sig(r))
		if !found || !r.ok do return .Invalid_Args
		switch {
		case f == .Application && name == "Id":
			b.app_id = i32(value)
		case f == .Value && name == "CurrentValue":
			if !a11y_set_value(ui, b.tree[k].node, value) do return .Invalid_Args
			a11y_after(ui)
		case:
			return .Invalid_Args
		}
		w := a11y_ret(b, m, "")
		a11y_ret_end(&w, m)
	case:
		return .Unknown_Method
	}
	return .Done
}

// Writes property `name` of interface `f` as a variant; false when there is
// no such property.
@(private)
a11y_property :: proc(ui: ^UI, k: i32, f: A11y_Iface, name: string, w: ^Dbus_Writer) -> bool {
	b := &ui.a11y_backend
	str :: proc(w: ^Dbus_Writer, s: string) {
		dbus_w_variant(w, "s")
		dbus_w_str(w, s)
	}
	int32 :: proc(w: ^Dbus_Writer, v: i32) {
		dbus_w_variant(w, "i")
		dbus_w_i32(w, v)
	}
	double :: proc(w: ^Dbus_Writer, v: f64) {
		dbus_w_variant(w, "d")
		dbus_w_f64(w, v)
	}
	switch f {
	case .Accessible:
		switch name {
		case "Name":
			if k >= 0 {
				str(w, b.tree[k].name)
			} else {
				str(w, ui.config.title if ui.config.title != "" else program_name())
			}
		case "Description":  str(w, b.tree[k].description if k >= 0 else "")
		case "Locale":       str(w, b.locale)
		case "AccessibleId": str(w, a11y_id(ui, k))
		case "HelpText":     str(w, "")
		case "ChildCount":   int32(w, i32(len(b.tree[k].children)) if k >= 0 else 1)
		case "Parent":
			dbus_w_variant(w, "(so)")
			switch {
			case k >= 0:           a11y_w_obj(b, w, b.tree[k].parent) // the window's is the root
			case b.desktop[0] != "": a11y_w_ref(w, b.desktop[0], b.desktop[1])
			case:                  a11y_w_ref(w, "", ATSPI_NULL)
			}
		case:
			return false
		}
	case .Application:
		switch name {
		case "ToolkitName":  str(w, "Skald")
		case "Version":      str(w, ODIN_VERSION) // Skald has no releases; the compiler it was built with
		case "AtspiVersion": str(w, "2.1")
		case "Id":           int32(w, b.app_id)
		case:                return false
		}
	case .Action:
		if name != "NActions" do return false
		int32(w, i32(card(a11y_actions(ui, b.tree[k].node.index))))
	case .Value:
		a := &b.tree[k]
		switch name {
		case "MinimumValue":     double(w, a.range[1])
		case "MaximumValue":     double(w, a.range[2])
		case "MinimumIncrement": double(w, a.step)
		case "CurrentValue":     double(w, a.range[0])
		case "Text":             str(w, a.value)
		case:                    return false
		}
	case .Text:
		a := &b.tree[k]
		text := a11y_text_of(a)
		switch name {
		case "CharacterCount": int32(w, i32(utf8.rune_count_in_string(text)))
		case "CaretOffset":    int32(w, a11y_chars(text, int(a.caret)))
		case:                  return false
		}
	case .Component, .Editable_Text:
		return false
	}
	return true
}

// The object's states as AT-SPI's 64 state bits.
@(private)
a11y_states :: proc(ui: ^UI, k: i32) -> u64 {
	if k < 0 do return 0
	return transmute(u64)a11y_state_set(ui, &ui.a11y_backend.tree[k])
}

@(private)
a11y_state_set :: proc(ui: ^UI, a: ^Accessible) -> bit_set[Atspi_State; u64] {
	out: bit_set[Atspi_State; u64] = {.Visible}
	// Inert nodes (behind an open dialog) cannot be acted on: AT-SPI has no
	// such state, insensitive is the nearest.
	if .Disabled not_in a.states && .Inert not_in a.states do out += {.Enabled, .Sensitive}
	if a.bounds.w > 0 && a.bounds.h > 0 do out += {.Showing}
	if .Focusable in a.states do out += {.Focusable}
	if .Focused in a.states do out += {.Focused}
	if .Checked in a.states do out += {.Checked}
	if .Selected in a.states do out += {.Selected}
	if .Expandable in a.states do out += {.Expandable, .Expanded if .Expanded in a.states else .Collapsed}
	if .Modal in a.states do out += {.Modal}
	if .Editable in a.states do out += {.Editable if .Read_Only not_in a.states else .Read_Only, .Multi_Line if .Multiline in a.states else .Single_Line}
	if a.description != "" do out += {.Has_Tooltip}
	#partial switch a.role {
	case .Window:                               if a11y_active(ui) do out += {.Active}
	case .Check_Box, .Switch, .Radio_Button:    out += {.Checkable}
	case .Tab, .Option:                         out += {.Selectable}
	case .Slider:                               out += {.Horizontal}
	}
	return out
}

// The window has input focus (always, without a window).
@(private)
a11y_active :: proc(ui: ^UI) -> bool {
	return !window_is_open(ui) || window_focused(ui)
}

// The node's id, "" for none.
@(private)
a11y_id :: proc(ui: ^UI, k: i32) -> string {
	if k < 0 do return ""
	return ui.nodes[ui.a11y_backend.tree[k].node.index].id
}

// What to add to window coordinates for coordinate type `coord` (screen,
// window, parent) of object k.
@(private)
a11y_shift :: proc(ui: ^UI, k: i32, coord: u32) -> [2]f32 {
	b := &ui.a11y_backend
	switch coord {
	case 0:
		return a11y_window_pos(ui)
	case 2:
		if p := b.tree[k].parent; p >= 0 do return {-b.tree[p].bounds.x, -b.tree[p].bounds.y}
	}
	return {}
}

// The window's position on screen where the platform knows it (not on
// Wayland), else 0, 0: screen coordinates are then window coordinates.
@(private)
a11y_window_pos :: proc(ui: ^UI) -> [2]f32 {
	pos, _ := window_position(ui)
	return pos
}

@(private)
a11y_inside :: proc(r: Rect, p: [2]f32) -> bool {
	return p.x >= r.x && p.y >= r.y && p.x < r.x + r.w && p.y < r.y + r.h
}

// Characters in `s` before byte offset `at`.
@(private)
a11y_chars :: proc(s: string, at: int) -> i32 {
	return i32(utf8.rune_count_in_string(s[:clamp(at, 0, len(s))]))
}

// Replies

@(private)
a11y_ret :: proc(b: ^A11y_Backend, m: ^Dbus_Message, sig: string) -> Dbus_Writer {
	w, _ := dbus_begin(&b.bus, .Method_Return, {destination = m.sender, reply_serial = m.serial, signature = sig})
	return w
}

// Ends a reply; dropped when the caller wants none.
@(private)
a11y_ret_end :: proc(w: ^Dbus_Writer, m: ^Dbus_Message) {
	if m.flags & DBUS_NO_REPLY_EXPECTED != 0 {
		dbus_cancel(w)
	} else {
		dbus_end(w)
	}
}

@(private)
a11y_ret_str :: proc(b: ^A11y_Backend, m: ^Dbus_Message, v: string) {
	w := a11y_ret(b, m, "s")
	dbus_w_str(&w, v)
	a11y_ret_end(&w, m)
}

@(private)
a11y_ret_i32 :: proc(b: ^A11y_Backend, m: ^Dbus_Message, v: i32) {
	w := a11y_ret(b, m, "i")
	dbus_w_i32(&w, v)
	a11y_ret_end(&w, m)
}

@(private)
a11y_ret_u32 :: proc(b: ^A11y_Backend, m: ^Dbus_Message, v: u32) {
	w := a11y_ret(b, m, "u")
	dbus_w_u32(&w, v)
	a11y_ret_end(&w, m)
}

@(private)
a11y_ret_bool :: proc(b: ^A11y_Backend, m: ^Dbus_Message, v: bool) {
	w := a11y_ret(b, m, "b")
	dbus_w_bool(&w, v)
	a11y_ret_end(&w, m)
}

@(private)
a11y_error :: proc(b: ^A11y_Backend, m: ^Dbus_Message, name, text: string) {
	w, _ := dbus_begin(&b.bus, .Error, {destination = m.sender, reply_serial = m.serial, error_name = name, signature = "s"})
	dbus_w_str(&w, text)
	a11y_ret_end(&w, m)
}

// A reference to an object: (bus name, path).
@(private)
a11y_w_ref :: proc(w: ^Dbus_Writer, name, path: string) {
	dbus_w_struct(w)
	dbus_w_str(w, name)
	dbus_w_str(w, path)
}

// A reference to one of ours: tree index, -1 for the root.
@(private)
a11y_w_obj :: proc(b: ^A11y_Backend, w: ^Dbus_Writer, k: i32) {
	a11y_w_ref(w, b.bus.name, ATSPI_ROOT if k < 0 else a11y_path(b.tree[k].node))
}

@(private)
a11y_w_rect :: proc(w: ^Dbus_Writer, r: Rect, shift: [2]f32) {
	dbus_w_struct(w)
	dbus_w_i32(w, i32(math.round(r.x + shift.x)))
	dbus_w_i32(w, i32(math.round(r.y + shift.y)))
	dbus_w_i32(w, i32(math.round(r.w)))
	dbus_w_i32(w, i32(math.round(r.h)))
}

// Introspection data for an object with interfaces `ifaces`.
@(private)
a11y_introspect :: proc(ifaces: bit_set[A11y_Iface]) -> string {
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, INTROSPECT_HEAD)
	for f in ifaces do strings.write_string(&sb, INTROSPECT[f])
	strings.write_string(&sb, "</node>\n")
	return strings.to_string(sb)
}

@(private)
INTROSPECT_HEAD :: `<!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
<node>
<interface name="org.freedesktop.DBus.Introspectable"><method name="Introspect"><arg direction="out" type="s"/></method></interface>
<interface name="org.freedesktop.DBus.Properties">
<method name="Get"><arg direction="in" type="s"/><arg direction="in" type="s"/><arg direction="out" type="v"/></method>
<method name="GetAll"><arg direction="in" type="s"/><arg direction="out" type="a{sv}"/></method>
<method name="Set"><arg direction="in" type="s"/><arg direction="in" type="s"/><arg direction="in" type="v"/></method>
</interface>
`

@(private)
INTROSPECT := [A11y_Iface]string {
	.Accessible = `<interface name="org.a11y.atspi.Accessible">
<property name="Name" type="s" access="read"/><property name="Description" type="s" access="read"/>
<property name="Parent" type="(so)" access="read"/><property name="ChildCount" type="i" access="read"/>
<property name="Locale" type="s" access="read"/><property name="AccessibleId" type="s" access="read"/>
<property name="HelpText" type="s" access="read"/>
<method name="GetChildAtIndex"><arg direction="in" type="i"/><arg direction="out" type="(so)"/></method>
<method name="GetChildren"><arg direction="out" type="a(so)"/></method>
<method name="GetIndexInParent"><arg direction="out" type="i"/></method>
<method name="GetRelationSet"><arg direction="out" type="a(ua(so))"/></method>
<method name="GetRole"><arg direction="out" type="u"/></method>
<method name="GetRoleName"><arg direction="out" type="s"/></method>
<method name="GetLocalizedRoleName"><arg direction="out" type="s"/></method>
<method name="GetState"><arg direction="out" type="au"/></method>
<method name="GetAttributes"><arg direction="out" type="a{ss}"/></method>
<method name="GetApplication"><arg direction="out" type="(so)"/></method>
<method name="GetInterfaces"><arg direction="out" type="as"/></method>
</interface>
`,
	.Application = `<interface name="org.a11y.atspi.Application">
<property name="ToolkitName" type="s" access="read"/><property name="Version" type="s" access="read"/>
<property name="AtspiVersion" type="s" access="read"/><property name="Id" type="i" access="readwrite"/>
<method name="GetLocale"><arg direction="in" type="u"/><arg direction="out" type="s"/></method>
</interface>
`,
	.Component = `<interface name="org.a11y.atspi.Component">
<method name="Contains"><arg direction="in" type="i"/><arg direction="in" type="i"/><arg direction="in" type="u"/><arg direction="out" type="b"/></method>
<method name="GetAccessibleAtPoint"><arg direction="in" type="i"/><arg direction="in" type="i"/><arg direction="in" type="u"/><arg direction="out" type="(so)"/></method>
<method name="GetExtents"><arg direction="in" type="u"/><arg direction="out" type="(iiii)"/></method>
<method name="GetPosition"><arg direction="in" type="u"/><arg direction="out" type="i"/><arg direction="out" type="i"/></method>
<method name="GetSize"><arg direction="out" type="i"/><arg direction="out" type="i"/></method>
<method name="GetLayer"><arg direction="out" type="u"/></method>
<method name="GetMDIZOrder"><arg direction="out" type="n"/></method>
<method name="GrabFocus"><arg direction="out" type="b"/></method>
<method name="GetAlpha"><arg direction="out" type="d"/></method>
</interface>
`,
	.Action = `<interface name="org.a11y.atspi.Action">
<property name="NActions" type="i" access="read"/>
<method name="GetDescription"><arg direction="in" type="i"/><arg direction="out" type="s"/></method>
<method name="GetName"><arg direction="in" type="i"/><arg direction="out" type="s"/></method>
<method name="GetLocalizedName"><arg direction="in" type="i"/><arg direction="out" type="s"/></method>
<method name="GetKeyBinding"><arg direction="in" type="i"/><arg direction="out" type="s"/></method>
<method name="GetActions"><arg direction="out" type="a(sss)"/></method>
<method name="DoAction"><arg direction="in" type="i"/><arg direction="out" type="b"/></method>
</interface>
`,
	.Value = `<interface name="org.a11y.atspi.Value">
<property name="MinimumValue" type="d" access="read"/><property name="MaximumValue" type="d" access="read"/>
<property name="MinimumIncrement" type="d" access="read"/><property name="CurrentValue" type="d" access="readwrite"/>
<property name="Text" type="s" access="read"/>
</interface>
`,
	.Text = `<interface name="org.a11y.atspi.Text">
<property name="CharacterCount" type="i" access="read"/><property name="CaretOffset" type="i" access="read"/>
<method name="GetText"><arg direction="in" type="i"/><arg direction="in" type="i"/><arg direction="out" type="s"/></method>
<method name="GetCharacterAtOffset"><arg direction="in" type="i"/><arg direction="out" type="i"/></method>
<method name="GetNSelections"><arg direction="out" type="i"/></method>
<method name="GetSelection"><arg direction="in" type="i"/><arg direction="out" type="i"/><arg direction="out" type="i"/></method>
<method name="GetStringAtOffset"><arg direction="in" type="i"/><arg direction="in" type="u"/><arg direction="out" type="s"/><arg direction="out" type="i"/><arg direction="out" type="i"/></method>
<method name="GetTextAtOffset"><arg direction="in" type="i"/><arg direction="in" type="u"/><arg direction="out" type="s"/><arg direction="out" type="i"/><arg direction="out" type="i"/></method>
<method name="GetTextBeforeOffset"><arg direction="in" type="i"/><arg direction="in" type="u"/><arg direction="out" type="s"/><arg direction="out" type="i"/><arg direction="out" type="i"/></method>
<method name="GetTextAfterOffset"><arg direction="in" type="i"/><arg direction="in" type="u"/><arg direction="out" type="s"/><arg direction="out" type="i"/><arg direction="out" type="i"/></method>
<method name="GetAttributes"><arg direction="in" type="i"/><arg direction="out" type="a{ss}"/><arg direction="out" type="i"/><arg direction="out" type="i"/></method>
<method name="GetDefaultAttributes"><arg direction="out" type="a{ss}"/></method>
<method name="GetCharacterExtents"><arg direction="in" type="i"/><arg direction="in" type="u"/><arg direction="out" type="i"/><arg direction="out" type="i"/><arg direction="out" type="i"/><arg direction="out" type="i"/></method>
<method name="GetOffsetAtPoint"><arg direction="in" type="i"/><arg direction="in" type="i"/><arg direction="in" type="u"/><arg direction="out" type="i"/></method>
</interface>
`,
	.Editable_Text = `<interface name="org.a11y.atspi.EditableText">
<method name="SetTextContents"><arg direction="in" type="s"/><arg direction="out" type="b"/></method>
<method name="InsertText"><arg direction="in" type="i"/><arg direction="in" type="s"/><arg direction="in" type="i"/><arg direction="out" type="b"/></method>
<method name="DeleteText"><arg direction="in" type="i"/><arg direction="in" type="i"/><arg direction="out" type="b"/></method>
</interface>
`,
}

// While a window is open the main thread sleeps in `window_wait`, so a
// helper thread waits on the bus connection and wakes it (`window_wake`)
// when it is ready (as for the control socket, control_posix.odin), then
// waits until `a11y_backend_poll` read it. A windowless app polls the
// connection itself (control_io).
@(private)
A11y_Watcher :: struct {
	thread:  ^thread.Thread,
	fd:      posix.FD, // the connection; these four are shared with the thread
	out:     bool,     // wait for it to take output too
	waiting: bool,     // the thread woke the main thread and waits for `resume`
	stop:    bool,
	resume:  sync.Sema,
	pipe:    [2]posix.FD, // written to make the thread re-read `fd` and `out`
	ui:      ^UI,         // whose window `window_wake` wakes
}

@(private)
a11y_watch_start :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	w := new(A11y_Watcher, ui.allocator)
	w.ui = ui
	if posix.pipe(&w.pipe) != .OK {
		free(w, ui.allocator)
		return
	}
	set_nonblocking(w.pipe[0])
	set_nonblocking(w.pipe[1])
	c := a11y_conn(b)
	w.fd = c.fd
	w.out = len(c.outbuf) > 0 // the first bytes may not have left yet
	b.watcher = w
	w.thread = thread.create_and_start_with_poly_data(w, a11y_watch_run)
}

// Also called before the window closes (a11y_backend_destroy): the thread
// must not wake a window that is gone.
@(private)
a11y_watch_stop :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	w := b.watcher
	if w == nil do return
	sync.atomic_store(&w.stop, true)
	a11y_watch_poke(w)
	sync.sema_post(&w.resume)
	thread.join(w.thread)
	thread.destroy(w.thread)
	posix.close(w.pipe[0])
	posix.close(w.pipe[1])
	free(w, ui.allocator)
	b.watcher = nil
}

// Hands the thread the connection to wait on (the session bus, then the
// accessibility bus) and whether output waits.
@(private)
a11y_watch_update :: proc(b: ^A11y_Backend) {
	w := b.watcher
	c := a11y_conn(b)
	if w == nil || c == nil do return
	out := len(c.outbuf) > 0
	if sync.atomic_load(&w.fd) == c.fd && sync.atomic_load(&w.out) == out do return
	sync.atomic_store(&w.fd, c.fd)
	sync.atomic_store(&w.out, out)
	a11y_watch_poke(w)
}

@(private)
a11y_watch_poke :: proc(w: ^A11y_Watcher) {
	poke := [1]u8{1}
	posix.write(w.pipe[1], raw_data(poke[:]), 1)
}

@(private)
a11y_watch_run :: proc(w: ^A11y_Watcher) {
	for !sync.atomic_load(&w.stop) {
		fds := [2]posix.pollfd{{fd = sync.atomic_load(&w.fd), events = {.IN}}, {fd = w.pipe[0], events = {.IN}}}
		if sync.atomic_load(&w.out) do fds[0].events += {.OUT}
		if posix.poll(&fds[0], 2, -1) <= 0 do continue
		if sync.atomic_load(&w.stop) do break
		if .IN in fds[1].revents {
			buf: [64]u8
			for posix.read(w.pipe[0], raw_data(buf[:]), len(buf)) > 0 {}
		}
		if fds[0].revents != {} {
			sync.atomic_store(&w.waiting, true)
			window_wake(w.ui) // fails only when the queue is full, which wakes the loop anyway
			sync.sema_wait(&w.resume)
		}
	}
}

#+build linux
package skald

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:time"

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
	frame:     u64, // the UI frame the tree is from...
	taken:     time.Tick, // ...and when it was looked at
	focused:   u32,
	active:    bool, // the window has input focus, as last announced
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
// The cache of every object, which clients read once and keep up to date
// from its signals.
@(private)
ATSPI_CACHE :: "/org/a11y/atspi/cache"
@(private)
ATSPI_CACHE_IFACE :: "org.a11y.atspi.Cache"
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
		if len(b.listeners) == 0 {
			_ = a11y_take_announcements(ui) // nobody hears them
			return
		}
		had := len(b.bus.outbuf)
		if !a11y_waits(ui, b.taken) do a11y_refresh(ui)
		a11y_window_events(ui)
		a11y_announce_events(ui)
		dbus_batch(&b.bus, had)
		if !dbus_flush(&b.bus) {
			a11y_stop(ui)
			return
		}
		watcher_sync(ui) // output left waits for the socket
	case .Session, .Bus, .Embedding, .Disabled:
		_ = a11y_take_announcements(ui)
	}
}

// Answers its requests; true when that made events for the app.
@(private)
a11y_backend_poll :: proc(ui: ^UI) -> bool {
	b := &ui.a11y_backend
	if b.link == .Off || b.link == .Disabled do return false
	had := len(ui.events)
	#partial switch b.link {
	case .Session: a11y_poll_session(ui)
	case:          a11y_poll_bus(ui)
	}
	switch {
	case b.link == .Disabled: // stopped
	case b.session.state != .Closed && b.link != .Session:
		// The accessibility bus is open: the session bus's part is done. The
		// window's watcher may be polling its descriptor, so it is held out
		// of poll() while that closes and goes on with the new connection:
		// no thread polls a descriptor that is closed (or taken by something
		// else after).
		watcher_hold(ui)
		dbus_close(&b.session)
		watcher_release(ui)
	case:
		watcher_sync(ui) // output left waits for the socket
	}
	return len(ui.events) > had
}

@(private)
a11y_backend_destroy :: proc(ui: ^UI) {
	a11y_stop(ui)
}

// The connection to wait on and for what: for the window's watcher
// (watcher_fds), and a windowless app's poll (control_io).
@(private)
a11y_backend_pollfd :: proc(ui: ^UI) -> (p: Poll_Fd, ok: bool) {
	c := a11y_conn(&ui.a11y_backend)
	if c == nil do return
	return poll_fd(c.fd, true, len(c.outbuf) > 0), true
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
	watcher_sync(ui)
}

// Turns the backend off for good.
@(private)
a11y_stop :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	watcher_hold(ui) // (released once its connections are gone)
	defer watcher_release(ui)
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
		// The session connection closes in `a11y_backend_poll`, with the
		// watcher held off it.
		b.call = 0
		b.link = .Bus
		return
	}
	if c.state == .Broken {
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
		had := len(c.outbuf)
		switch m.type {
		case .Method_Call:                 a11y_call(ui, &m)
		case .Method_Return, .Error:       a11y_reply(ui, &m)
		case .Signal:                      a11y_signal(ui, &m)
		case .Invalid:
		}
		// Answers a peer asked for and does not read pile up: past the
		// ceiling the connection goes (dbus_flush says so).
		dbus_batch(c, had)
		if dbus_piled_up(c) && !dbus_flush(c) {
			a11y_stop(ui)
			return
		}
	}
	if b.link == .Disabled do return
	if c.state == .Broken {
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
// events for the difference while someone listens. A tree that differs in
// nothing stays as it is.
@(private)
a11y_refresh :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	if b.built && b.frame == ui.frame && b.focused == live(ui, ui.focused) do return
	b.taken = time.tick_now()
	ui.a11y_due = false
	cur := accessibility_tree(ui)
	cur_at := a11y_indices(cur, context.temp_allocator)
	if b.built {
		changes := a11y_diff(b.tree, cur, b.at)
		if len(b.listeners) > 0 && b.link == .Ready do a11y_events(ui, cur, cur_at, changes)
		if len(changes) == 0 && (len(cur) > 0 || len(b.tree) == 0) { // (a root that shows no more takes all of the tree)
			// (Most frames: an animation, a caret that blinks, bounds that
			// no one sees.)
			b.frame, b.focused = ui.frame, live(ui, ui.focused)
			return
		}
	}
	// Kept in an arena of its own: the tree's strings point into node data
	// and temp memory.
	virtual.arena_free_all(&b.arena)
	al := virtual.arena_allocator(&b.arena)
	b.tree = make([]Accessible, len(cur), al)
	b.at = make([]i32, len(cur_at), al)
	copy(b.at, cur_at)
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
	b.built, b.frame, b.focused = true, ui.frame, live(ui, ui.focused)
}

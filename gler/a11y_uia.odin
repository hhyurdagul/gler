#+build windows
package gler

import "base:runtime"
import "core:mem/virtual"
import "core:os"
import "core:sync"
import win "core:sys/windows"
import "core:time"
import SDL "vendor:sdl3"

// The UI Automation backend (a11y.odin): Narrator, NVDA and other clients on
// Windows ask a window for its elements with a message, WM_GETOBJECT, and get
// COM objects they call.
//
// The window's procedure is wrapped to answer that message; until it comes
// the backend does nothing at all. It makes the window an element
// (IRawElementProviderFragmentRoot) and, as clients walk the tree, one more
// per Accessible they reach. The objects take their answers from the
// published tree, rebuilt when the UI changed since. `UseComThreading` has
// COM hand every call to the UI's thread through its message loop, so calls
// run where SDL takes messages (`window_next`, `pumping`) and while clients
// are told what changed: between the app's turns. A call that comes elsewhere
// (as the UI goes, UI Automation asks elements which ones they are) is
// answered from the tree as it was published, and acts on nothing.
//
// Events come from `a11y_diff` of each update against that tree, and only
// while a client listens for some. What changed is noted when the tree is
// published and told by `a11y_backend_sync`, never from inside a call.
//
// Clients keep objects longer than the nodes they stand for, and than the
// UI: an object holds a `Uia_Link`, which outlives both, and answers
// "element not available" once its node or its UI is gone.

@(private)
A11y_Backend :: struct {
	state:   Uia_State,
	com:     bool, // CoInitializeEx is ours to undo
	core:    Uia_Core,
	hwnd:    win.HWND,
	next:    win.WNDPROC, // the window's own procedure
	link:    ^Uia_Link,
	objects: map[Node]^Uia_Object, // the elements handed out, each with a reference of ours
	using published: A11y_Published,
	news:    [dynamic]Uia_Item, // what changed and was not told
	stale:   bool, // nodes left the tree: their elements are to be let go
	told:    Node, // the focused node, as last told
}

@(private)
Uia_State :: enum u8 {
	Off,      // not tried yet
	Quiet,    // waiting for a client to ask about the window
	Asked,
	Disabled, // not wanted, or it cannot
}

// What an object knows of its UI, shared by all of a UI's objects.
@(private)
Uia_Link :: struct {
	refs:   i32,
	thread: win.DWORD, // the UI's: `ui` is read on it alone
	ui:     ^UI,       // nil once the UI is gone
}

@(private)
Uia_Item :: struct {
	node: Node,
	news: bit_set[Uia_News; u32],
}

// An interface of an object, as its caller holds it: a pointer to a pointer
// to the interface's procedures.
@(private)
Uia_Slot :: struct {
	procs:  rawptr,
	object: ^Uia_Object,
}

// A COM object: a node's element, one of its patterns, or a range of its
// text. On the process's heap: it may outlive the UI and its allocator.
@(private)
Uia_Object :: struct {
	slots:    [3]Uia_Slot, // an element: its interfaces in the order of Uia_Face; else the first alone
	face:     Uia_Face,    // .Simple: an element
	refs:     i32,
	link:     ^Uia_Link,
	node:     Node,
	from, to: int, // a range: bytes of the node's text
}

@(private)
UIA_PROP :: "Gler.UI"

// Brings assistive technology up to date after an update.
@(private)
a11y_backend_sync :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	if b.state == .Off do uia_start(ui)
	if b.state != .Asked || !b.core.UiaClientsAreListening() {
		_ = a11y_take_announcements(ui) // nobody hears them
		clear(&b.news)
	} else if !a11y_waits(ui, b.taken) {
		uia_refresh(ui)
	}
	if b.state != .Asked do return
	// UI Automation waits for its own threads in here, and hands on what
	// clients ask meanwhile: the UI is up to date and at rest, so they may act
	// on it as they do where the loop takes messages.
	ui.window.os.pumping = true
	defer ui.window.os.pumping = false
	if b.stale do uia_let_go(ui)
	if b.core.UiaClientsAreListening() do uia_tell(ui)
}

// (Requests come as window messages: window_wait.)
@(private)
a11y_backend_poll :: proc(ui: ^UI) -> bool {
	return false
}

@(private)
a11y_backend_destroy :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	if b.hwnd != nil {
		if uintptr(win.GetWindowLongPtrW(b.hwnd, win.GWLP_WNDPROC)) == uintptr(rawptr(uia_window_proc)) {
			win.SetWindowLongPtrW(b.hwnd, win.GWLP_WNDPROC, win.LONG_PTR(uintptr(rawptr(b.next))))
			win.RemovePropW(b.hwnd, win.L(UIA_PROP))
		} else {
			// Another program's hook calls ours: ours stays, passing on.
			win.SetPropW(b.hwnd, win.L(UIA_PROP), nil)
		}
	}
	if b.link != nil {
		// While they still answer: UI Automation asks an element which one it is.
		for _, o in b.objects do uia_disconnect(b, o)
		b.link.ui = nil // from here on every object says that it is gone
		for _, o in b.objects do uia_release(&o.slots[0])
		b.core.UiaReturnRawElementProvider(b.hwnd, 0, 0, nil) // the window's elements are done with
		uia_link_release(b.link)
	}
	if b.com do win.CoUninitialize()
	delete(b.objects)
	delete(b.news)
	virtual.arena_destroy(&b.arena)
	b^ = {state = .Disabled}
}

// Hooks the window's procedure, to hear a client ask.
@(private)
uia_start :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	if !is_window_open(ui) do return
	b.state = .Disabled
	if os.get_env("GLER_A11Y", context.temp_allocator) == "0" do return
	b.hwnd = win.HWND(SDL.GetPointerProperty(SDL.GetWindowProperties(ui.window.os.handle), SDL.PROP_WINDOW_WIN32_HWND_POINTER, nil))
	if b.hwnd == nil do return // (SDL's dummy driver)
	if !win.SetPropW(b.hwnd, win.L(UIA_PROP), win.HANDLE(ui)) do return
	b.next = win.WNDPROC(rawptr(uintptr(win.SetWindowLongPtrW(b.hwnd, win.GWLP_WNDPROC, win.LONG_PTR(uintptr(rawptr(uia_window_proc)))))))
	b.state = .Quiet
}

@(private)
uia_window_proc :: proc "system" (hwnd: win.HWND, msg: win.UINT, w: win.WPARAM, l: win.LPARAM) -> win.LRESULT {
	ui := (^UI)(win.GetPropW(hwnd, win.L(UIA_PROP)))
	if ui == nil do return win.DefWindowProcW(hwnd, msg, w, l)
	if msg == win.WM_GETOBJECT && i32(l) == UIA_ROOT_OBJECT_ID {
		context = uia_context(ui)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		if o := uia_asked(ui); o != nil do return ui.a11y_backend.core.UiaReturnRawElementProvider(hwnd, w, l, &o.slots[0])
	}
	return win.CallWindowProcW(ui.a11y_backend.next, hwnd, msg, w, l)
}

// The context of calls from outside.
@(private)
uia_context :: proc "contextless" (ui: ^UI) -> runtime.Context {
	c := runtime.default_context()
	c.allocator = ui.allocator
	return c
}

// A client asked about the window: its element, nil when there is no UI
// Automation to answer through.
@(private)
uia_asked :: proc(ui: ^UI) -> ^Uia_Object {
	b := &ui.a11y_backend
	if b.state == .Quiet {
		b.state = .Disabled
		if !uia_load(&b.core) do return nil
		// COM hands calls to this thread only when it is an apartment of its
		// own, as SDL made it.
		r := win.CoInitializeEx(nil, .APARTMENTTHREADED)
		if r < 0 do return nil
		b.com = true
		b.link = new(Uia_Link, runtime.heap_allocator())
		b.link^ = {refs = 1, thread = win.GetCurrentThreadId(), ui = ui}
		b.objects = make(map[Node]^Uia_Object, ui.allocator)
		b.news = make([dynamic]Uia_Item, ui.allocator)
		b.state = .Asked
		window_wake(ui) // to have a tree that what changes from now on is told against
	}
	return uia_element(ui, handle(ui, ui.root)) if b.state == .Asked else nil
}

@(private)
uia_load :: proc(core: ^Uia_Core) -> bool {
	dll := win.LoadLibraryExW(win.L("UIAutomationCore.dll"), nil, {.LOAD_LIBRARY_SEARCH_SYSTEM32})
	if dll == nil do return false
	get :: proc(dll: win.HMODULE, to: ^$T, name: cstring) -> bool {
		to^ = transmute(T)win.GetProcAddress(dll, name)
		return to^ != nil
	}
	_ = get(dll, &core.UiaDisconnectProvider, "UiaDisconnectProvider")
	_ = get(dll, &core.UiaRaiseNotificationEvent, "UiaRaiseNotificationEvent")
	return get(dll, &core.UiaReturnRawElementProvider, "UiaReturnRawElementProvider") &&
		get(dll, &core.UiaHostProviderFromHwnd, "UiaHostProviderFromHwnd") &&
		get(dll, &core.UiaClientsAreListening, "UiaClientsAreListening") &&
		get(dll, &core.UiaRaiseAutomationEvent, "UiaRaiseAutomationEvent") &&
		get(dll, &core.UiaRaiseAutomationPropertyChangedEvent, "UiaRaiseAutomationPropertyChangedEvent") &&
		get(dll, &core.UiaRaiseStructureChangedEvent, "UiaRaiseStructureChangedEvent") &&
		get(dll, &core.UiaGetReservedNotSupportedValue, "UiaGetReservedNotSupportedValue")
}

// Objects

// The element of `node`, made the first time; the backend's reference to it.
@(private)
uia_element :: proc(ui: ^UI, node: Node) -> ^Uia_Object {
	b := &ui.a11y_backend
	if o, ok := b.objects[node]; ok do return o
	o := uia_make(b.link, .Simple, node)
	b.objects[node] = o
	return o
}

// A new object with one reference.
@(private)
uia_make :: proc(link: ^Uia_Link, face: Uia_Face, node: Node, from := 0, to := 0) -> ^Uia_Object {
	o := new(Uia_Object, runtime.heap_allocator())
	o^ = {face = face, refs = 1, link = link, node = node, from = from, to = to}
	sync.atomic_add(&link.refs, 1)
	o.slots[0] = {UIA_PROCS[face], o}
	if face == .Simple {
		o.slots[1] = {UIA_PROCS[.Fragment], o}
		if node == handle(link.ui, link.ui.root) do o.slots[2] = {UIA_PROCS[.Root], o}
	}
	return o
}

@(private)
uia_link_release :: proc "contextless" (link: ^Uia_Link) {
	if sync.atomic_sub(&link.refs, 1) > 1 do return
	context = runtime.default_context()
	free(link, runtime.heap_allocator())
}

// IUnknown, of every interface. References are counted from any thread.

@(private)
uia_query :: proc "system" (this: ^Uia_Slot, iid: ^win.GUID, out: ^rawptr) -> win.HRESULT {
	if out == nil do return COM_E_INVALIDARG
	out^ = nil
	o := this.object
	k := -1
	switch {
	case iid^ == IID_IUNKNOWN, iid^ == UIA_IID[o.face]:            k = 0
	case o.face == .Simple && iid^ == UIA_IID[.Fragment]:          k = 1
	case o.slots[2].procs != nil && iid^ == UIA_IID[.Root]:        k = 2
	case o.face == .Text && iid^ == IID_TEXT_2:                    k = 0
	case o.face == .Range && iid^ == IID_OWN_RANGE:                k = 0
	}
	if k < 0 do return COM_E_NOINTERFACE
	uia_add_ref(this)
	out^ = &o.slots[k]
	return win.S_OK
}

@(private)
uia_add_ref :: proc "system" (this: ^Uia_Slot) -> win.ULONG {
	return win.ULONG(sync.atomic_add(&this.object.refs, 1) + 1)
}

@(private)
uia_release :: proc "system" (this: ^Uia_Slot) -> win.ULONG {
	o := this.object
	left := sync.atomic_sub(&o.refs, 1) - 1
	if left == 0 {
		uia_link_release(o.link)
		context = runtime.default_context()
		free(o, runtime.heap_allocator())
	}
	return win.ULONG(left)
}

// `o` as its caller gets it: a reference for them (`uia_make`'s own is
// theirs already).
@(private)
uia_give :: proc(o: ^Uia_Object, face := Uia_Face.Simple) -> rawptr {
	uia_add_ref(&o.slots[0])
	return &o.slots[int(face)]
}

// The published tree and what is told of it

// Publishes the tree when the UI changed since it was built, noting what
// changed for clients that listen.
@(private)
uia_refresh :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	if a11y_published_is_current(ui, &b.published) do return
	b.taken = time.tick_now()
	ui.a11y_due = false
	cur := a11y_tree(ui)
	cur_at := a11y_indices(cur, context.temp_allocator)
	if b.built {
		changes := a11y_diff(b.tree, cur, b.at)
		if len(changes) == 0 && (len(cur) > 0 || len(b.tree) == 0) {
			a11y_published_mark(ui, &b.published)
			return
		}
		if b.core.UiaClientsAreListening() do uia_note(ui, cur, changes)
		b.stale = true
	}
	a11y_publish(ui, &b.published, cur, cur_at)
	// In a call: what was noted is told by the loop's next turn.
	if ui.window.os.pumping && len(b.news) > 0 do window_wake(ui)
}

// Notes what `changes` (a11y_diff of the published tree against `cur`) are
// to clients.
@(private)
uia_note :: proc(ui: ^UI, cur: []Accessible, changes: []A11y_Change) {
	b := &ui.a11y_backend
	// Text that changed in a live region, or came into it: the region speaks.
	live :: proc(b: ^A11y_Backend, cur: []Accessible, at: i32) {
		for k := at; k >= 0; k = cur[k].parent do if cur[k].live != .Off {
			append(&b.news, Uia_Item{cur[k].node, {.Live}})
			return
		}
	}
	for ch in changes {
		a := &cur[ch.index]
		if .Added in ch.kinds {
			#partial switch a.role {
			case .Dialog:          append(&b.news, Uia_Item{a.node, {.Dialog}})
			case .Tooltip:         append(&b.news, Uia_Item{a.node, {.Tooltip}})
			case .Menu, .List_Box: append(&b.news, Uia_Item{a.node, {.Menu}})
			}
			if a.name != "" do live(b, cur, ch.index)
			continue
		}
		p := &b.tree[b.at[a.node.index]] // there: not Added
		news: bit_set[Uia_News; u32]
		if .Children in ch.kinds do news += {.Children}
		if .Role in ch.kinds do news += {.Role}
		if .Name in ch.kinds {
			news += {.Name}
			live(b, cur, ch.index)
		}
		if .Description in ch.kinds do news += {.Help}
		if .Value in ch.kinds {
			if a.value != p.value do news += {.Value, .Text} if .Editable in a.states else {.Value}
			if a.range != p.range do news += {.Range}
			if a.caret != p.caret || a.anchor != p.anchor do news += {.Caret}
		}
		if .Attributes in ch.kinds {
			if a.level != p.level do news += {.Heading}
			if a.live != p.live do news += {.Live_Setting}
		}
		flipped := a.states ~ p.states
		if flipped & {.Disabled, .Inert} != {} do news += {.Enabled}
		if .Invalid in flipped do news += {.Valid}
		if flipped & {.Checked, .Indeterminate} != {} && (a.role == .Check_Box || a.role == .Switch) do news += {.Toggled}
		if flipped & {.Expanded, .Expandable} != {} do news += {.Expanded}
		if on := uia_picked(a); on != uia_picked(p) do news += {.Picked, .Selected} if on else {.Picked}
		if uia_shows(a) != uia_shows(p) do news += {.Offscreen}
		if news != {} do append(&b.news, Uia_Item{a.node, news})
	}
}

@(private)
uia_shows :: proc(a: ^Accessible) -> bool {
	return a.bounds.w > 0 && a.bounds.h > 0
}

// Whether the item `a` is the chosen one of its group, or one of them.
@(private)
uia_picked :: proc(a: ^Accessible) -> bool {
	return .Selected in a.states || (a.role == .Radio_Button && .Checked in a.states)
}

// Tells the clients what was noted, where the focus is when it moved, and
// what the app announced. (UI Automation asks the elements back while it
// takes an event: the tree is published by then.)
@(private)
uia_tell :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	items := make([]Uia_Item, len(b.news), context.temp_allocator)
	copy(items, b.news[:])
	clear(&b.news)
	for item in items {
		for n in item.news {
			// (Looked up each time: a client that was told may have acted.)
			k := a11y_index_of(b.tree, b.at, item.node) or_break
			provider := &uia_element(ui, item.node).slots[0]
			switch {
			case n == .Children:
				b.core.UiaRaiseStructureChangedEvent(provider, 2, nil, 0) // the children, whichever: read them again
			case n < .Children:
				value := uia_property(ui, k, UIA_NEWS_PROPERTIES[n])
				b.core.UiaRaiseAutomationPropertyChangedEvent(provider, i32(UIA_NEWS_PROPERTIES[n]), {}, value)
				VariantClear(&value)
			case:
				b.core.UiaRaiseAutomationEvent(provider, UIA_EVENTS[n])
			}
		}
	}
	// (A window in the background has no focus to follow; back in front, the
	// focus is told again.)
	focus := uia_focus(ui) if window_focused(ui) else {}
	if focus != b.told {
		b.told = focus
		if focus != {} do b.core.UiaRaiseAutomationEvent(&uia_element(ui, focus).slots[0], UIA_EVENT_FOCUS)
	}
	for a in a11y_take_announcements(ui) {
		if b.core.UiaRaiseNotificationEvent == nil || len(b.tree) == 0 do break
		text, activity := uia_bstr(a.text), uia_bstr("gler.announce")
		// Assertive: at once, before what else waits; polite: in its turn.
		b.core.UiaRaiseNotificationEvent(&uia_element(ui, b.tree[0].node).slots[0], 4, 0 if a.live == .Assertive else 2, text, activity)
		win.SysFreeString(text)
		win.SysFreeString(activity)
	}
}

// The node of the published tree that the user is on, {} for none: the
// focused one, or the row of it that is the user's place (set_active_row).
@(private)
uia_focus :: proc(ui: ^UI) -> Node {
	b := &ui.a11y_backend
	k, there := a11y_index_of(b.tree, b.at, ui.focused)
	if !there do return {}
	if _, shows := a11y_index_of(b.tree, b.at, b.tree[k].active); shows do return b.tree[k].active
	return b.tree[k].node
}

// Lets go of the elements whose nodes left the tree: UI Automation drops
// what it kept of them, and clients that hold them hear that they are gone.
@(private)
uia_let_go :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	b.stale = false
	root := handle(ui, ui.root)
	gone := make([dynamic]^Uia_Object, context.temp_allocator)
	for node, o in b.objects {
		if _, there := a11y_index_of(b.tree, b.at, node); !there && node != root do append(&gone, o)
	}
	for o in gone do delete_key(&b.objects, o.node)
	for o in gone {
		uia_disconnect(b, o)
		uia_release(&o.slots[0])
	}
}

// Has UI Automation drop what it keeps of `o`, whoever still holds it.
@(private)
uia_disconnect :: proc(b: ^A11y_Backend, o: ^Uia_Object) {
	if b.core.UiaDisconnectProvider != nil do b.core.UiaDisconnectProvider(&o.slots[0])
}

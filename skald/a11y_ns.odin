#+build darwin
package skald

import "base:intrinsics"
import "base:runtime"
import "core:mem/virtual"
import "core:os"
import "core:time"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"
import SDL "vendor:sdl3"

// The macOS backend (a11y.odin): VoiceOver and other assistive technology
// read an app through AppKit, which asks the window's content view for the
// elements in it. SDL made that view, so its class gets the three methods
// AppKit starts from (children, hit test, focused element: `ns_attach`), and
// the window's class the last of them, since SDL gives the keyboard to the
// window and not to the view.
//
// An element (`SkaldAccessibilityElement`, a subclass of
// NSAccessibilityElement registered at run time) holds a node's handle and
// computes what it is asked from the published tree. It answers by attribute
// name, AppKit's older protocol (a11y_ns_element.odin): the newer one has no
// words for some of what a node says (AXInvalid, headings' levels, live
// regions, scrolling into view), and WebKit and Chrome answer the same way.
//
// Nothing is built until AppKit asks for the first time, which it does when
// assistive technology looks at the window; from then on each update is
// compared with the published tree and what changed is posted
// (a11y_ns_events.odin). All of it is on the main thread: AppKit asks while
// SDL waits for events (`window_wait`).
//
// Assistive technology may keep an element as long as it likes. The backend
// holds one reference to each it made for a node in the tree; when the node
// goes, or the UI does, the element forgets both, answers as gone, and lives
// until its last reference goes.

@(private)
A11y_Backend :: struct {
	using published: A11y_Published,
	view:            Ns_Id, // the window's content view, nil until attached
	elements:        map[Node]Ns_Id, // one reference each
	tried:           bool, // attached, or not to be
	asked:           bool, // assistive technology looked: changes are posted
	place:           Node, // where the user is, as last posted (ns_place)
}

// Any object.
@(private)
Ns_Id :: ^NS.Object

// What an element holds (its `skald` ivar).
@(private)
Ns_Ref :: struct {
	ui:      ^UI, // nil: the node or the UI is gone
	node:    Node,
	leaving: bool, // its end is being posted: it is still there for that (ns_let_go)
}

@(require)
foreign import appkit "system:AppKit.framework"

@(default_calling_convention = "c")
foreign appkit {
	NSAccessibilityPostNotification :: proc(element: Ns_Id, name: Ns_Id) ---
	NSAccessibilityPostNotificationWithUserInfo :: proc(element: Ns_Id, name: Ns_Id, info: Ns_Id) ---
	NSAccessibilityRoleDescription :: proc(role: Ns_Id, subrole: Ns_Id) -> Ns_Id ---
	NSAccessibilityActionDescription :: proc(action: Ns_Id) -> Ns_Id ---
	NSAccessibilityFrameInView :: proc(view: Ns_Id, frame: NS.Rect) -> NS.Rect ---
}

@(private)
objc_send :: intrinsics.objc_send

// The classes, made once: main thread only.
@(private)
ns_element_class: NS.Class
@(private)
ns_ref_offset: uintptr // of the `skald` ivar in an element
@(private)
ns_view_class: NS.Class // SDL's, with our methods
@(private)
ns_view_key: u8 // its address is the key of a view's UI (an associated object)

@(private)
a11y_backend_sync :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	if !b.tried && is_window_open(ui) do ns_attach(ui)
	if !b.asked {
		_ = a11y_take_announcements(ui) // nobody hears them
		return
	}
	NS.scoped_autoreleasepool()
	if !a11y_waits(ui, b.taken) do ns_refresh(ui)
	ns_announce(ui)
}

// Requests come through AppKit while SDL waits for events; what they did
// wakes the wait (ns_done).
@(private)
a11y_backend_poll :: proc(ui: ^UI) -> bool {
	return false
}

@(private)
a11y_backend_destroy :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	NS.scoped_autoreleasepool()
	if b.view != nil do objc.objc_setAssociatedObject(b.view, &ns_view_key, nil, .Assign)
	for _, element in b.elements do ns_let_go(element)
	delete(b.elements)
	virtual.arena_destroy(&b.arena)
	b^ = {tried = true}
}

// Has the window's content view answer for `ui`. (SDL's dummy driver, which
// tests use, has no NSWindow.)
@(private)
ns_attach :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	b.tried = true
	if os.get_env("SKALD_A11Y", context.temp_allocator) == "0" do return
	window := Ns_Id(SDL.GetPointerProperty(SDL.GetWindowProperties(ui.window.os.handle), SDL.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
	if window == nil do return
	view := objc_send(Ns_Id, window, "contentView")
	if view == nil do return
	if ns_view_class == nil {
		// (`class`, not the object's own: key-value observing may have put a
		// subclass of its own on top, and hides it from `class`.)
		ns_view_class = objc_send(NS.Class, view, "class")
		ns_method(ns_view_class, "accessibilityChildren", "@@:", rawptr(ns_view_children))
		ns_method(ns_view_class, "accessibilityHitTest:", "@@:{CGPoint=dd}", rawptr(ns_view_hit_test))
		ns_method(ns_view_class, "accessibilityFocusedUIElement", "@@:", rawptr(ns_view_focused))
		ns_method(objc_send(NS.Class, window, "class"), "accessibilityFocusedUIElement", "@@:", rawptr(ns_window_focused))
	}
	b.view = view
	b.elements = make(map[Node]Ns_Id, ui.allocator)
	objc.objc_setAssociatedObject(view, &ns_view_key, Ns_Id(ui), .Assign) // only a pointer: never retained
}

@(private)
ns_method :: proc(class: NS.Class, name, types: cstring, imp: rawptr) {
	objc.class_addMethod(class, objc.sel_registerName(name), objc.IMP(imp), types)
}

// --- The view and the window ---

// The UI `view` answers for, asked for by assistive technology: nil for
// another view of SDL's.
@(private)
ns_ui_of :: proc "contextless" (view: Ns_Id) -> ^UI {
	return (^UI)(objc.objc_getAssociatedObject(view, &ns_view_key))
}

@(private)
ns_view_super :: proc "contextless" (view: Ns_Id) -> objc.objc_super {
	return {view, objc.class_getSuperclass(ns_view_class)}
}

@(private)
ns_view_children :: proc "c" (self: Ns_Id, cmd: NS.SEL) -> Ns_Id {
	ui := ns_ui_of(self)
	if ui == nil {
		up := ns_view_super(self)
		return Ns_Id(objc.objc_msgSendSuper(&up, cmd))
	}
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ns_ask(ui)
	return ns_children(ui, 0)
}

@(private)
ns_view_hit_test :: proc "c" (self: Ns_Id, cmd: NS.SEL, point: NS.Point) -> Ns_Id {
	if ui := ns_ui_of(self); ui != nil {
		context = runtime.default_context()
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		ns_ask(ui)
		if hit := ns_hit(ui, ns_from_screen(ui, point)); hit != nil do return hit
	}
	// (Not through the variadic declaration: arguments go elsewhere there on arm64.)
	send := (proc "c" (up: ^objc.objc_super, cmd: NS.SEL, point: NS.Point) -> Ns_Id)(objc.objc_msgSendSuper)
	up := ns_view_super(self)
	return send(&up, cmd, point)
}

@(private)
ns_view_focused :: proc "c" (self: Ns_Id, cmd: NS.SEL) -> Ns_Id {
	if ui := ns_ui_of(self); ui != nil {
		context = runtime.default_context()
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		ns_ask(ui)
		if at := ns_focused(ui); at != nil do return at
	}
	up := ns_view_super(self)
	return Ns_Id(objc.objc_msgSendSuper(&up, cmd))
}

@(private)
ns_window_focused :: proc "c" (self: Ns_Id, cmd: NS.SEL) -> Ns_Id {
	view := objc_send(Ns_Id, self, "contentView")
	return objc_send(Ns_Id, view, "accessibilityFocusedUIElement") if view != nil else nil
}

// Assistive technology looks: the tree is as the UI is, and what changes
// from now on is posted.
@(private)
ns_ask :: proc(ui: ^UI) {
	ui.a11y_backend.asked = true
	ns_refresh(ui)
}

// --- Elements ---

// The element of `tree[k]`, made when first asked for. Borrowed from the
// backend.
@(private)
ns_element :: proc(ui: ^UI, k: i32) -> Ns_Id {
	b := &ui.a11y_backend
	node := b.tree[k].node
	if element, ok := b.elements[node]; ok do return element
	element := objc_send(Ns_Id, Ns_Id(objc.class_createInstance(ns_make_element_class(), 0)), "init")
	ns_ref(element)^ = {ui = ui, node = node}
	b.elements[node] = element
	return element
}

@(private)
ns_ref :: proc "contextless" (element: Ns_Id) -> ^Ns_Ref {
	return (^Ns_Ref)(uintptr(element) + ns_ref_offset)
}

// The node or the UI of `element` is gone: it says so (which also has AppKit
// drop it from its tables) and answers nothing from now on. AppKit posts
// nothing about an element it is to ignore, so it is there until that is
// said. Released with the pool: AppKit may be asking it right now.
@(private)
ns_let_go :: proc(element: Ns_Id) {
	ns_ref(element)^ = {leaving = true}
	NSAccessibilityPostNotification(element, ns_string("AXUIElementDestroyed"))
	ns_ref(element).leaving = false
	objc_send(Ns_Id, element, "autorelease")
}

@(private)
ns_make_element_class :: proc() -> NS.Class {
	if ns_element_class != nil do return ns_element_class
	class := objc.objc_allocateClassPair(intrinsics.objc_find_class("NSAccessibilityElement"), "SkaldAccessibilityElement", 0)
	objc.class_addIvar(class, "skald", size_of(Ns_Ref), 3, "{Ns_Ref=^vIIB}") // (3: 8 byte alignment; zeroed)
	ns_method(class, "accessibilityAttributeNames", "@@:", rawptr(ns_attribute_names))
	ns_method(class, "accessibilityAttributeValue:", "@@:@", rawptr(ns_attribute_value))
	ns_method(class, "accessibilityIsAttributeSettable:", "B@:@", rawptr(ns_attribute_settable))
	ns_method(class, "accessibilitySetValue:forAttribute:", "v@:@@", rawptr(ns_attribute_set))
	ns_method(class, "accessibilityParameterizedAttributeNames", "@@:", rawptr(ns_param_names))
	ns_method(class, "accessibilityAttributeValue:forParameter:", "@@:@@", rawptr(ns_param_value))
	ns_method(class, "accessibilityActionNames", "@@:", rawptr(ns_action_names))
	ns_method(class, "accessibilityActionDescription:", "@@:@", rawptr(ns_action_description))
	ns_method(class, "accessibilityPerformAction:", "v@:@", rawptr(ns_action_perform))
	ns_method(class, "accessibilityHitTest:", "@@:{CGPoint=dd}", rawptr(ns_element_hit_test))
	ns_method(class, "accessibilityFocusedUIElement", "@@:", rawptr(ns_element_focused))
	ns_method(class, "accessibilityNotifiesWhenDestroyed", "B@:", rawptr(ns_yes))
	// What AppKit asks of an element itself, by the newer protocol.
	ns_method(class, "accessibilityIsIgnored", "B@:", rawptr(ns_element_ignored))
	ns_method(class, "isAccessibilityElement", "B@:", rawptr(ns_element_there))
	ns_method(class, "accessibilityRole", "@@:", rawptr(ns_element_role))
	ns_method(class, "accessibilityParent", "@@:", rawptr(ns_element_parent))
	ns_method(class, "accessibilityChildren", "@@:", rawptr(ns_element_children))
	ns_method(class, "accessibilityFrame", "{CGRect={CGPoint=dd}{CGSize=dd}}@:", rawptr(ns_element_frame))
	objc.objc_registerClassPair(class)
	ns_ref_offset = uintptr(objc.ivar_getOffset(objc.class_getInstanceVariable(class, "skald")))
	ns_element_class = class
	return class
}

// --- The tree as macOS has it ---

// How a node of the tree shows on macOS.
@(private)
Ns_Fate :: enum u8 {
	Shown,
	Through, // not itself: what is in it hangs from the element around it (a box that says nothing)
	Hidden,  // nor what is in it
}

@(private)
ns_fate :: proc(tree: []Accessible, k: i32) -> Ns_Fate {
	a := &tree[k]
	// Behind an open dialog: nothing there can be reached (as WebKit leaves
	// out what is outside an aria-modal dialog).
	if .Inert in a.states do return .Hidden
	#partial switch a.role {
	case .Group:
		if a.name == "" && a.description == "" && a.labelled_by == {} && a.live == .Off && a.states - {.Disabled} == {} do return .Through
	case .Label, .Image:
		// The text on a control is its name.
		if a.parent > 0 && len(a.children) == 0 && NS_ROLES[tree[a.parent].role].leaf do return .Hidden
	}
	return .Shown
}

// The node of the tree that `k`'s element hangs from: 0 for the window.
@(private)
ns_parent :: proc(tree: []Accessible, k: i32) -> i32 {
	p := tree[k].parent
	for p > 0 && ns_fate(tree, p) == .Through do p = tree[p].parent
	return max(p, 0)
}

@(private)
ns_add_children :: proc(tree: []Accessible, k: i32, out: ^[dynamic]i32) {
	for c in tree[k].children do switch ns_fate(tree, c) {
	case .Shown:   append(out, c)
	case .Through: ns_add_children(tree, c, out)
	case .Hidden:
	}
}

// The elements in `tree[k]`, as an NSArray.
@(private)
ns_children :: proc(ui: ^UI, k: i32) -> Ns_Id {
	tree := ui.a11y_backend.tree
	if len(tree) == 0 do return ns_array(nil)
	out := make([dynamic]i32, context.temp_allocator)
	ns_add_children(tree, k, &out)
	return ns_elements(ui, out[:])
}

@(private)
ns_elements :: proc(ui: ^UI, list: []i32) -> Ns_Id {
	ids := make([]Ns_Id, len(list), context.temp_allocator)
	for k, j in list do ids[j] = ns_element(ui, k)
	return ns_array(ids)
}

// Where the user is: the focused node, or the row it says they are on
// (set_active_row).
@(private)
ns_place :: proc(ui: ^UI, tree: []Accessible, at: []i32) -> (node: Node) {
	f := live(ui, ui.focused)
	if f == 0 do return
	k, ok := a11y_index_of(tree, at, handle(ui, f))
	if !ok do return
	if row, there := a11y_index_of(tree, at, tree[k].active); there && ns_fate(tree, row) == .Shown do return tree[row].node
	return tree[k].node if ns_fate(tree, k) == .Shown else {}
}

@(private)
ns_focused :: proc(ui: ^UI) -> Ns_Id {
	b := &ui.a11y_backend
	k, ok := a11y_index_of(b.tree, b.at, ns_place(ui, b.tree, b.at))
	return ns_element(ui, k) if ok else nil
}

// The element under window point `p`, nil for none.
@(private)
ns_hit :: proc(ui: ^UI, p: [2]f32) -> Ns_Id {
	b := &ui.a11y_backend
	for i := hit_test(ui, p); i != 0; i = ui.nodes[i].parent {
		if k, ok := a11y_index_of(b.tree, b.at, handle(ui, i)); ok && k > 0 && ns_fate(b.tree, k) == .Shown do return ns_element(ui, k)
	}
	return nil
}

// The published tree is as the UI is, elements of nodes that went are let
// go, and what changed is posted.
@(private)
ns_refresh :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	if a11y_published_is_current(ui, &b.published) do return
	b.taken = time.tick_now()
	ui.a11y_due = false
	cur := accessibility_tree(ui)
	cur_at := a11y_indices(cur, context.temp_allocator)
	notes: Ns_Notes
	left := len(cur) == 0 // a node that went shows as a change of its parent's children (or it was the window)
	if b.built {
		changes := a11y_diff(b.tree, cur, b.at)
		if len(changes) == 0 && (len(cur) > 0 || len(b.tree) == 0) {
			a11y_published_mark(ui, &b.published)
			return
		}
		ns_collect(ui, cur, cur_at, changes, &notes)
		for ch in changes do if .Children in ch.kinds {
			left = true
			break
		}
	}
	gone := make([dynamic]Node, context.temp_allocator)
	if left do for node in b.elements do if _, there := a11y_index_of(cur, cur_at, node); !there do append(&gone, node)
	a11y_publish(ui, &b.published, cur, cur_at)
	place := ns_place(ui, b.tree, b.at)
	moved := place != b.place
	b.place = place
	// AppKit may ask elements things while it posts: the tree is the new one.
	for node in gone {
		element := b.elements[node]
		delete_key(&b.elements, node)
		ns_let_go(element)
	}
	ns_post(ui, &notes, moved, len(gone) > 0)
}

// After a request did something: the UI and the tree as they are now, and
// the app's loop awake for the events it made and the frame to draw.
@(private)
ns_done :: proc(ui: ^UI) {
	update(ui)
	ns_refresh(ui)
	window_wake(ui)
}

// --- Points and rects ---

// A rect in window coordinates on the screen: points, y up.
@(private)
ns_to_screen :: proc(ui: ^UI, r: Rect) -> NS.Rect {
	view := ui.a11y_backend.view
	u := NS.Float(ui.window.os.units)
	out := NS.Rect{{NS.Float(r.x) * u, NS.Float(r.y) * u}, {NS.Float(r.w) * u, NS.Float(r.h) * u}}
	if !objc_send(bool, view, "isFlipped") do out.origin.y = objc_send(NS.Rect, view, "bounds").size.height - out.origin.y - out.size.height
	return NSAccessibilityFrameInView(view, out)
}

// A point on the screen in window coordinates.
@(private)
ns_from_screen :: proc(ui: ^UI, point: NS.Point) -> [2]f32 {
	origin := ns_to_screen(ui, {})
	u := NS.Float(ui.window.os.units)
	return {f32((point.x - origin.origin.x) / u), f32((origin.origin.y - point.y) / u)}
}

// --- Objects (autoreleased) ---

@(private)
ns_string :: proc(s: string) -> Ns_Id {
	text := objc_send(Ns_Id, objc_send(Ns_Id, NS.String, "alloc"), "initWithBytes:length:encoding:", raw_data(s), NS.UInteger(len(s)), NS.UInteger(4)) // 4: UTF-8
	if text == nil do return ns_string("") // not UTF-8
	return objc_send(Ns_Id, text, "autorelease")
}

@(private)
ns_array :: proc(ids: []Ns_Id) -> Ns_Id {
	return objc_send(Ns_Id, NS.Array, "arrayWithObjects:count:", raw_data(ids), NS.UInteger(len(ids)))
}

@(private)
ns_strings :: proc(list: []string) -> Ns_Id {
	ids := make([]Ns_Id, len(list), context.temp_allocator)
	for s, k in list do ids[k] = ns_string(s)
	return ns_array(ids)
}

@(private)
ns_int :: proc(v: int) -> Ns_Id {
	return objc_send(Ns_Id, NS.Number, "numberWithInteger:", NS.Integer(v))
}

@(private)
ns_float :: proc(v: f64) -> Ns_Id {
	return objc_send(Ns_Id, NS.Number, "numberWithDouble:", v)
}

@(private)
ns_bool :: proc(v: bool) -> Ns_Id {
	return objc_send(Ns_Id, NS.Number, "numberWithBool:", v)
}

@(private)
ns_dictionary :: proc(keys, values: []Ns_Id) -> Ns_Id {
	return objc_send(Ns_Id, NS.Dictionary, "dictionaryWithObjects:forKeys:count:", raw_data(values), raw_data(keys), NS.UInteger(len(keys)))
}

// `object`'s text, in temp memory; false for what is no NSString (a client
// may send anything).
@(private)
ns_text :: proc(object: Ns_Id) -> (string, bool) {
	if object == nil || !objc_send(bool, object, "isKindOfClass:", intrinsics.objc_find_class("NSString")) do return "", false
	p := objc_send(cstring, object, "UTF8String")
	if p == nil do return "", false
	return clone(string(p), context.temp_allocator), true
}

@(private)
ns_number :: proc(object: Ns_Id) -> (f64, bool) {
	if object == nil || !objc_send(bool, object, "isKindOfClass:", intrinsics.objc_find_class("NSNumber")) do return 0, false
	return objc_send(f64, object, "doubleValue"), true
}

// An NSValue holding what Objective-C encodes as `type` (its name, in fact:
// "{_NSRange=QQ}", "{CGPoint=dd}").
@(private)
ns_holds :: proc(object: Ns_Id, type: string) -> bool {
	if object == nil || !objc_send(bool, object, "isKindOfClass:", intrinsics.objc_find_class("NSValue")) do return false
	encoding := string(objc_send(cstring, object, "objCType"))
	return len(encoding) > len(type) && encoding[1:len(type) + 1] == type
}

@(private)
ns_range_of :: proc(object: Ns_Id) -> (r: NS.Range, ok: bool) {
	if !ns_holds(object, "_NSRange") do return
	return objc_send(NS.Range, object, "rangeValue"), true
}

@(private)
ns_range :: proc(from, to: int) -> Ns_Id {
	return objc_send(Ns_Id, NS.Value, "valueWithRange:", NS.Range{NS.UInteger(from), NS.UInteger(max(to - from, 0))})
}

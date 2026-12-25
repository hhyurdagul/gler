#+build darwin:default
package skald

// What the macOS backend posts (a11y_ns.odin). macOS has a few
// notifications, posted on the element they are about; a client reads what
// it wants to know then. A node's place on screen is asked for whenever it is
// needed: moves are not posted.

@(private)
Ns_Post :: struct {
	node: Node,
	note: Ns_Note,
}

// A change of a live region's text, as the announcement macOS has instead of
// live regions outside of web pages.
@(private)
Ns_Said :: struct {
	text: string,
	live: Live,
}

// What to post for a new tree, gathered while the old one is still there.
// (In temp memory.)
@(private)
Ns_Notes :: struct {
	posts:  [dynamic]Ns_Post,
	late:   [dynamic]Ns_Post, // about where the user is: last, so that VoiceOver says it
	laid:   [dynamic]Node, // whose children changed
	said:   [dynamic]Ns_Said,
}

// The most elements a layout notification names: a client looks at the window
// again past a few.
@(private)
NS_LAID_MAX :: 16

// NSAccessibilityPriorityLevel.
@(private)
NS_PRIORITY := [Live]int {
	.Off       = 10,
	.Polite    = 50,
	.Assertive = 90,
}

@(private)
ns_collect :: proc(ui: ^UI, cur: []Accessible, cur_at: []i32, changes: []A11y_Change, out: ^Ns_Notes) {
	b := &ui.a11y_backend
	out.posts.allocator, out.late.allocator, out.laid.allocator, out.said.allocator = context.temp_allocator, context.temp_allocator, context.temp_allocator, context.temp_allocator
	place := ns_place(ui, cur, cur_at)
	note :: proc(out: ^Ns_Notes, place, node: Node, note: Ns_Note) {
		append(&out.late if node == place else &out.posts, Ns_Post{node, note})
	}
	// Once a container, however many of its items changed.
	note_once :: proc(out: ^Ns_Notes, node: Node, note: Ns_Note) {
		for p in out.posts do if p == {node, note} do return
		append(&out.posts, Ns_Post{node, note})
	}
	for ch in changes {
		a := &cur[ch.index]
		if a.text_name && a.name != "" && ch.kinds & {.Added, .Name} != {} do ns_live_change(b, cur, ch, out)
		if .Added in ch.kinds {
			if .Selected in a.states do ns_selection_change(cur, ch.index, out, note_once)
			continue
		}
		p := &b.tree[b.at[a.node.index]] // there: not Added
		if ch.kinds & {.Children, .Role} != {} {
			append(&out.laid, a.node)
			if (a.role == .Table || a.role == .Tree) && .Children in ch.kinds do note_once(out, a.node, .Row_Count)
		}
		if .Name in ch.kinds do note(out, place, a.node, .Value if a.role == .Label else .Title)
		if .Value in ch.kinds {
			if a.value != p.value || a.range != p.range do note(out, place, a.node, .Value)
			if ns_has_text(a) && (a.caret != p.caret || a.anchor != p.anchor) do note(out, place, a.node, .Selected_Text)
		}
		if .States in ch.kinds {
			flipped := a.states ~ p.states
			if .Checked in flipped || (.Selected in flipped && a.role == .Tab) || (.Indeterminate in flipped && .Value not_in ch.kinds) do note(out, place, a.node, .Value)
			if .Selected in flipped do ns_selection_change(cur, ch.index, out, note_once)
			if .Expanded in flipped {
				to := Ns_Note.Expanded
				if a.role == .Tree_Item do to = .Row_Expanded if .Expanded in a.states else .Row_Collapsed
				note(out, place, a.node, to)
			}
			if .Invalid in flipped do note(out, place, a.node, .Invalid)
			if .Busy in flipped do note(out, place, a.node, .Busy)
		}
	}
}

// The item `cur[k]` was selected or no longer is: its list says so.
@(private)
ns_selection_change :: proc(cur: []Accessible, k: i32, out: ^Ns_Notes, note_once: proc(out: ^Ns_Notes, node: Node, note: Ns_Note)) {
	for p := cur[k].parent; p > 0; p = cur[p].parent {
		#partial switch cur[p].role {
		case .Table, .Tree:              note_once(out, cur[p].node, .Selected_Rows)
		case .Tab_List, .List_Box, .Menu, .List: note_once(out, cur[p].node, .Selected_Children)
		case: continue
		}
		return
	}
}

// A text changed or came: said when it is in a live region that was there
// before (an alert that comes is said too, as in browsers).
@(private)
ns_live_change :: proc(b: ^A11y_Backend, cur: []Accessible, ch: A11y_Change, out: ^Ns_Notes) {
	for r := ch.index; r >= 0; r = cur[r].parent do if cur[r].live != .Off {
		_, there := a11y_index_of(b.tree, b.at, cur[r].node)
		if there || cur[r].live == .Assertive do append(&out.said, Ns_Said{cur[ch.index].name, cur[r].live})
		return
	}
}

// Posts what was gathered, the new tree published. `moved`: the user's place
// is another node than the last posted. `gone`: elements went.
@(private)
ns_post :: proc(ui: ^UI, notes: ^Ns_Notes, moved, gone: bool) {
	b := &ui.a11y_backend
	if len(notes.laid) > 0 || gone {
		ids := make([dynamic]Ns_Id, context.temp_allocator)
		for node in notes.laid {
			if len(ids) == NS_LAID_MAX do break
			k := a11y_index_of(b.tree, b.at, node) or_continue
			for k > 0 && ns_fate(b.tree, k) == .Through do k = b.tree[k].parent
			if k > 0 && ns_fate(b.tree, k) == .Shown do append(&ids, ns_element(ui, k))
		}
		keys, values := []Ns_Id{ns_string("AXUIElementsKey")}, []Ns_Id{ns_array(ids[:])}
		NSAccessibilityPostNotificationWithUserInfo(objc_send(Ns_Id, b.view, "window"), ns_string("AXLayoutChanged"), ns_dictionary(keys, values) if len(ids) > 0 else nil)
	}
	for p in notes.posts do ns_post_one(ui, p)
	if moved {
		if b.place != {} {
			ns_post_one(ui, {b.place, .Focus})
		} else {
			NSAccessibilityPostNotification(objc_send(Ns_Id, b.view, "window"), ns_string(NS_NOTES[.Focus]))
		}
	}
	for p in notes.late do ns_post_one(ui, p)
	for s in notes.said do ns_say(ui, s.text, s.live)
}

@(private)
ns_post_one :: proc(ui: ^UI, p: Ns_Post) {
	b := &ui.a11y_backend
	k, ok := a11y_index_of(b.tree, b.at, p.node)
	if ok && k > 0 && ns_fate(b.tree, k) == .Shown do NSAccessibilityPostNotification(ns_element(ui, k), ns_string(NS_NOTES[p.note]))
}

// Has the screen reader say `text`.
@(private)
ns_say :: proc(ui: ^UI, text: string, live: Live) {
	window := objc_send(Ns_Id, ui.a11y_backend.view, "window")
	keys := []Ns_Id{ns_string("AXAnnouncementKey"), ns_string("AXPriorityKey")}
	values := []Ns_Id{ns_string(text), ns_int(NS_PRIORITY[live])}
	NSAccessibilityPostNotificationWithUserInfo(window, ns_string("AXAnnouncementRequested"), ns_dictionary(keys, values))
}

// What the app announced (`announce`).
@(private)
ns_announce :: proc(ui: ^UI) {
	for a in a11y_take_announcements(ui) do ns_say(ui, a.text, a.live)
}

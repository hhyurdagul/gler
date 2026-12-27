package gler

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import "core:unicode/utf8"

@(private)
Reply :: struct {
	ok:    bool,
	body:  string, // JSON fields, each starting with ','
	error: string,
	extra: string, // a failure's JSON fields too (`check`'s issues), each starting with ','
}

// A command whose reply waits until the app has handled the events it caused.
@(private)
Pending :: struct {
	origin: Origin,
	result: string, // static string
	before: []Snap_Node,
	arena:  ^mem.Dynamic_Arena,
	keys:   []Key_Press, // a `key` command's keys (in `arena`)...
	next:   int,         // ...and the first not pressed yet (press_pending_keys)
	events: [dynamic]string, // the events it made, as the reply lists them (log_event; in `arena`)...
	raised: [Event_Kind]int, // ...and how many there were
	close:  bool,        // `window close`: whether the app refused is the result
	app:    bool,        // a command of the app's (add_command)...
	reply:  string,      // ...what it answered (reply_command, in `arena`)
	error:  string,      // ...or why it failed (fail_command)
	windows: []string,   // the app's windows when it began (in `arena`), for the reply to tell of those that opened or closed
}

@(private)
Key_Press :: struct {
	key:  Key,
	mods: Mods,
}

@(private)
begin_pending :: proc(ui: ^UI, origin: Origin, result: string) -> ^Pending {
	p := Pending{origin = origin, result = result}
	ui.by_pointer = false // a command acts as the keyboard, but for its presses
	update(ui)
	if ui.told.arena != nil && ui.told.frame == ui.frame {
		p.before, p.arena = ui.told.nodes, ui.told.arena
		ui.told = {}
		when CHECKED {
			frame := ui.frame
			now := snapshot_in(ui, context.temp_allocator) // (updates: an animation may have moved on since)
			assert(ui.frame != frame || same_snapshots(p.before, now), "the tree changed without a new frame")
		}
	} else {
		p.before, p.arena = snapshot_new(ui)
	}
	p.events.allocator = arena_of(&p)
	p.windows = window_names(ui, arena_of(&p))
	append(&ui.pending, p)
	return &ui.pending[len(ui.pending) - 1]
}

// The tree as the last reply told it. The next command of the same turn of
// the loop starts from there: nothing but commands ran since.
@(private)
Told :: struct {
	nodes: []Snap_Node,
	arena: ^mem.Dynamic_Arena,
	frame: u64,
}

@(private)
told_drop :: proc(ui: ^UI) {
	if ui.told.arena != nil do arena_free(ui, ui.told.arena)
	ui.told = {}
}

@(private)
snapshot_new :: proc(ui: ^UI) -> (nodes: []Snap_Node, arena: ^mem.Dynamic_Arena) {
	arena = new(mem.Dynamic_Arena, ui.allocator)
	mem.dynamic_arena_init(arena, ui.allocator, ui.allocator)
	return snapshot_in(ui, mem.dynamic_arena_allocator(arena)), arena
}

@(private = "file")
arena_free :: proc(ui: ^UI, arena: ^mem.Dynamic_Arena) {
	mem.dynamic_arena_destroy(arena)
	free(arena, ui.allocator)
}

@(private = "file")
same_snapshots :: proc(a, b: []Snap_Node) -> bool {
	if len(a) != len(b) do return false
	for x, i in a {
		y := b[i]
		if !same_strings(x.classes, y.classes) || x.key != y.key || x.text != y.text || x.placeholder != y.placeholder || x.tooltip != y.tooltip || x.action != y.action || x.info != y.info || x.caret != y.caret do return false
		if x.depth != y.depth || x.kind != y.kind || x.states != y.states || x.rect != y.rect || x.layout_rect != y.layout_rect || x.scroll != y.scroll || x.scroll_max != y.scroll_max || x.node != y.node do return false
	}
	return true
}

@(private)
arena_of :: proc(p: ^Pending) -> mem.Allocator {
	return mem.dynamic_arena_allocator(p.arena)
}

// The most events of a kind a reply lists (a `drag` makes one a step, a list
// that shows one a row).
@(private)
MAX_LOGGED_EVENTS :: 4

// Notes an event handed to the app or its widgets while a command's reply
// waits for them: with nothing changed, the reply still tells an event
// nobody acted on from no event at all.
@(private)
log_event :: proc(ui: ^UI, text: string, kind := Event_Kind.Action) {
	if kind == .Focus || kind == .Blur do return // the diff has them: +focus, -focus
	p := &ui.pending[0]
	p.raised[kind] += 1
	if p.raised[kind] <= MAX_LOGGED_EVENTS do append(&p.events, clone(text, arena_of(p)))
}

// `#save Action Save`, `#entry Key ctrl+k`: the node, the event and what it
// carries. In temp memory.
@(private)
event_text :: proc(ui: ^UI, ev: Event) -> string {
	b := strings.builder_make(context.temp_allocator)
	if n := live(ui, ev.node); n != 0 do fmt.sbprintf(&b, "%s ", node_key(ui, n))
	fmt.sbprint(&b, ev.kind)
	#partial switch ev.kind {
	case .Action:
		fmt.sbprintf(&b, " %s", ev.action.name)
		if ev.action.data != 0 do fmt.sbprintf(&b, " data=%d", ev.action.data)
		if ev.timer != 0 do strings.write_string(&b, " (timer)")
		switch ev.source {
		case .None:
		case .Post:    strings.write_string(&b, " (posted)")
		case .Widget:  strings.write_string(&b, " (raised by the widget)")
		case .Command: strings.write_string(&b, " (command)")
		case .Files:   fmt.sbprintf(&b, " (%d files)", len(ev.files))
		case .Quit, .Opener:
		}
	case .Close_Request:
		if ev.source == .Quit do strings.write_string(&b, " (the app is to end)")
		if ev.source == .Opener do strings.write_string(&b, " (its opener closes)")
	case .Change, .Submit: if ev.action.data != 0 do fmt.sbprintf(&b, " data=%d", ev.action.data)
	case .Key:            fmt.sbprintf(&b, " %s", key_string(ev.key, ev.mods))
	case .Replace:
		s := ev.selection
		from, to := live(ui, s.anchor), live(ui, s.caret)
		if from == 0 || to == 0 do break
		if !field_opts(ui, from).password do fmt.sbprintf(&b, " %q", ev.text)
		at :: proc(ui: ^UI, i: u32, offset: int) -> int {
			text := edit_value(ui, i)
			return strings.rune_count(text[:min(offset, len(text))])
		}
		fmt.sbprintf(&b, " for %s %d to %s %d", node_key(ui, from), at(ui, from, s.anchor_at), node_key(ui, to), at(ui, to, s.caret_at))
	case .Drag_End:       strings.write_string(&b, " (dropped)" if ev.dropped else " (not taken)")
	case .Zoom:           fmt.sbprintf(&b, " %.3f", ev.zoom)
	case .Fill:           fmt.sbprintf(&b, " %d", ev.index)
	case .Transition_End: fmt.sbprintf(&b, " %s", PROP_INFO[ev.prop].name)
	case .Animation_Iteration, .Animation_End: fmt.sbprintf(&b, " %s", ev.text)
	}
	return strings.to_string(b)
}

@(private)
free_pending :: proc(ui: ^UI, p: ^Pending) {
	arena_free(ui, p.arena)
}

// Presses a `key` command's keys from the first not pressed yet, until one
// makes events for the app while more follow: the app handles those first,
// as it would between keys typed one by one (a Submit reads the value
// before the next key changes it), and `finish_pending` presses the rest.
// Returns true when keys are left.
@(private)
press_pending_keys :: proc(ui: ^UI, p: ^Pending) -> bool {
	for p.next < len(p.keys) {
		k := p.keys[p.next]
		p.next += 1
		press_key(ui, k.key, k.mods)
		if len(ui.events) > 0 && p.next < len(p.keys) do return true
	}
	return false
}

// Replies to input commands once the app has handled their events. A `key`
// command with keys left presses them first; when that makes events, the
// reply (and every one after it) waits for the app again: returns true then,
// as while windows that would close along are still asked.
@(private)
finish_pending :: proc(ui: ^UI) -> (waiting: bool) {
	if len(ui.pending) == 0 do return false
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	done := 0
	defer {
		remove_range(&ui.pending, 0, done)
	}
	for &p in ui.pending {
		if p.next < len(p.keys) {
			ui.main.in_command = true // a recording has the command: its keys are not input of their own
			press_pending_keys(ui, &p)
			ui.main.in_command = false
			told_drop(ui)
			if len(ui.events) > 0 do return true
		}
		if p.close && ui.closing != nil && !window_going(ui) && !ui.quit do return true // not every window has answered
		if ui.told.arena == nil {
			ui.told.nodes, ui.told.arena = snapshot_new(ui)
			ui.told.frame = ui.frame
		}
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, `,"frame":%d`, ui.frame)
		if p.error == "" {
			strings.write_string(&b, `,"result":`)
			write_json_string(&b, "refused" if p.close && !ui.quit else p.result)
		}
		if p.reply != "" {
			strings.write_string(&b, `,"reply":`)
			write_json_string(&b, p.reply)
		}
		write_diff(ui, &b, p.before, ui.told.nodes)
		for n, kind in p.raised do if n > MAX_LOGGED_EVENTS do append(&p.events, fmt.tprintf("… %d more %v", n - MAX_LOGGED_EVENTS, kind))
		strings.write_string(&b, `,"events":`)
		write_json_strings(&b, p.events[:])
		write_window_changes(&b, p.windows, window_names(ui, context.temp_allocator))
		text := strings.to_string(b)
		deliver(ui, p.origin, Reply{error = p.error, extra = text} if p.error != "" else Reply{ok = true, body = text})
		free_pending(ui, &p)
		done += 1
	}
	return false
}

// A window closes: the commands that waited for the app to handle their
// events are answered now.
@(private)
finish_closed :: proc(ui: ^UI) {
	for &p in ui.pending do p.next = len(p.keys)
	finish_pending(ui)
	told_drop(ui)
}

// The names of the windows that stay open.
@(private)
window_names :: proc(ui: ^UI, allocator: mem.Allocator) -> []string {
	names := make([dynamic]string, 0, len(ui.main.windows), allocator)
	for w in ui.main.windows do if !window_going(w) do append(&names, clone(w.config.name, allocator))
	return names[:]
}

// `,"windows":["+settings"]`: the windows that opened (+) and closed (-);
// nothing when none did.
@(private)
write_window_changes :: proc(b: ^strings.Builder, before, after: []string) {
	has :: proc(list: []string, name: string) -> bool {
		for n in list do if n == name do return true
		return false
	}
	changes := make([dynamic]string, context.temp_allocator)
	for n in after do if !has(before, n) do append(&changes, fmt.tprintf("+%s", n))
	for n in before do if !has(after, n) do append(&changes, fmt.tprintf("-%s", n))
	if len(changes) == 0 do return
	strings.write_string(b, `,"windows":`)
	write_json_strings(b, changes[:])
}

// `,"diff":[...]`: what changed from `before` to `after`, compact; every
// change stays for the `diff` command.
@(private)
write_diff :: proc(ui: ^UI, b: ^strings.Builder, before, after: []Snap_Node) {
	lines, whole := diff_compact(before, after)
	strings.write_string(b, `,"diff":`)
	from := strings.builder_len(b^)
	write_json_strings(b, lines)
	delete(ui.last_diff, ui.allocator)
	if whole {
		ui.last_diff = strings.clone(strings.to_string(b^)[from:], ui.allocator)
		return
	}
	every := strings.builder_make(ui.allocator)
	write_json_strings(&every, diff_snapshots(before, after, context.temp_allocator))
	ui.last_diff = strings.clone(strings.to_string(every), ui.allocator)
	strings.builder_destroy(&every)
}

@(private)
write_json_strings :: proc(b: ^strings.Builder, list: []string) {
	strings.write_byte(b, '[')
	for s, k in list {
		if k > 0 do strings.write_byte(b, ',')
		write_json_string(b, s)
	}
	strings.write_byte(b, ']')
}

@(private)
deliver :: proc(win: ^UI, origin: Origin, reply: Reply) {
	ui := win.main
	switch origin {
	case FROM_FILE:   run_reply(ui, reply)
	case FROM_BRIDGE:
		strings.builder_reset(&ui.bridge_reply)
		strings.write_string(&ui.bridge_reply, format_reply(reply))
	case:           send_line(ui, origin, format_reply(reply))
	}
}

@(private)
format_reply :: proc(reply: Reply) -> string {
	b := strings.builder_make(0, len(reply.body) + 16, context.temp_allocator)
	if reply.ok {
		strings.write_string(&b, `{"ok":true`)
		strings.write_string(&b, reply.body)
		strings.write_byte(&b, '}')
	} else {
		strings.write_string(&b, `{"ok":false,"error":`)
		write_json_string(&b, reply.error)
		strings.write_string(&b, reply.extra)
		strings.write_byte(&b, '}')
	}
	return strings.to_string(b)
}

// Every node, or `roots` (in document order) and their subtrees, as indented
// text; `depth` >= 0: at most that many levels below them (write_subtree).
// The caller frees it.
@(private)
tree_text :: proc(ui: ^UI, roots: []Node, depth: int, allocator: runtime.Allocator) -> string {
	if roots == nil && depth < 0 do return snapshot_text(ui, allocator)
	b := strings.builder_make(allocator)
	w := tree_writer(ui, &b)
	defer tree_writer_free(&w)
	window := [1]Node{handle(ui, ui.root)}
	last: u32
	for r in roots if roots != nil else window[:] {
		if last != 0 && is_ancestor_or_self(ui, last, r.index) do continue // in it already
		last = r.index
		clear(&w.path)
		append(&w.path, node_key(ui, last))
		write_subtree(&w, last, 0, 0, depth, undisplayed(ui, last))
	}
	return strings.to_string(b)
}

// `"frame":N,"size":[w,h],"nodes":[...]` for every node or only `only`'s
// (in document order).
@(private)
write_layout_fields :: proc(b: ^strings.Builder, ui: ^UI, only: []Node) {
	fmt.sbprintf(b, `"frame":%d,"size":[%v,%v],"nodes":[`, ui.frame, ui.size.x, ui.size.y)
	if only == nil {
		all := strings.builder_make(ui.allocator)
		defer strings.builder_destroy(&all)
		w := tree_writer(ui, &all, json = true)
		defer tree_writer_free(&w)
		append(&w.path, "window")
		write_subtree(&w, ui.root, 0, 0, -1, undisplayed(ui, ui.root))
		strings.builder_grow(b, strings.builder_len(b^) + strings.builder_len(all) + 8)
		strings.write_string(b, strings.to_string(all))
	}
	for o, k in only {
		if k > 0 do strings.write_byte(b, ',')
		depth := 0
		for a := ui.nodes[o.index].parent; a != 0; a = ui.nodes[a].parent do depth += 1
		keep := Snap_Keep{allocator = context.temp_allocator}
		write_layout_node(b, snap_one(ui, o.index, node_key(ui, o.index), depth, undisplayed(ui, o.index), &keep))
	}
	strings.write_byte(b, ']')
}

@(private)
write_layout_node :: proc(b: ^strings.Builder, n: Snap_Node) {
	strings.write_string(b, `{"key":`)
	write_json_string(b, n.key)
	fmt.sbprintf(b, `,"kind":"%s","depth":%d,"rect":[%d,%d,%d,%d]`, KIND_NAMES[n.kind], n.depth, n.rect[0], n.rect[1], n.rect[2], n.rect[3])
	if len(n.classes) > 0 {
		strings.write_string(b, `,"classes":[`)
		for c, k in n.classes {
			if k > 0 do strings.write_byte(b, ',')
			write_json_string(b, c)
		}
		strings.write_byte(b, ']')
	}
	if shows_text(n.kind) {
		strings.write_string(b, `,"text":`)
		write_json_string(b, n.text)
	}
	if n.placeholder != "" {
		strings.write_string(b, `,"placeholder":`)
		write_json_string(b, n.placeholder)
	}
	if n.info != "" {
		strings.write_string(b, `,"info":`)
		write_json_string(b, n.info)
	}
	if n.caret != "" {
		strings.write_string(b, `,"caret":`)
		write_json_string(b, n.caret)
	}
	if n.scroll_max != {} {
		fmt.sbprintf(b, `,"scroll":[%d,%d],"scroll_max":[%d,%d]`, n.scroll[0], n.scroll[1], n.scroll_max[0], n.scroll_max[1])
	}
	if n.states != {} {
		strings.write_string(b, `,"states":[`)
		k := 0
		for s in n.states {
			if k > 0 do strings.write_byte(b, ',')
			write_json_string(b, SNAP_STATE_NAMES[s])
			k += 1
		}
		strings.write_byte(b, ']')
	}
	if n.action != "" {
		strings.write_string(b, `,"action":`)
		write_json_string(b, n.action)
	}
	strings.write_byte(b, '}')
}

// `[{"rule","node","selector","message","rect"}...]`: `rule` is the problem
// (ISSUE_NAMES), `node` the node's tree line, `selector` its key (what
// `click` and `expect` take), `rect` its box [x, y, w, h] in the window.
@(private)
write_issues :: proc(b: ^strings.Builder, ui: ^UI, issues: []Issue) {
	strings.write_byte(b, '[')
	for it, k in issues {
		if k > 0 do strings.write_byte(b, ',')
		strings.write_string(b, `{"rule":`)
		write_json_string(b, ISSUE_NAMES[it.kind])
		strings.write_string(b, `,"node":`)
		write_json_string(b, node_line(ui, it.node.index))
		strings.write_string(b, `,"selector":`)
		write_json_string(b, node_key(ui, it.node.index))
		strings.write_string(b, `,"message":`)
		write_json_string(b, it.message)
		r := ui.nodes[it.node.index].rect
		fmt.sbprintf(b, `,"rect":[%v,%v,%v,%v]}`, math.round(r.x), math.round(r.y), math.round(r.w), math.round(r.h))
	}
	strings.write_byte(b, ']')
}

@(private)
write_errors :: proc(b: ^strings.Builder, errs: []Style_Error) {
	strings.write_byte(b, '[')
	for e, k in errs {
		if k > 0 do strings.write_byte(b, ',')
		strings.write_string(b, `{"sheet":`)
		write_json_string(b, e.sheet)
		fmt.sbprintf(b, `,"line":%d,"col":%d,"message":`, e.line, e.col)
		write_json_string(b, e.message)
		strings.write_byte(b, '}')
	}
	strings.write_byte(b, ']')
}

// Writes `s` as a JSON string. Bytes that are not valid UTF-8 (text from a
// file, say) go out as U+FFFD, so the reply stays valid JSON.
@(private)
write_json_string :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	from := 0 // where what is not written yet starts
	for i := 0; i < len(s); {
		ch := s[i]
		if ch >= 0x20 && ch < 0x80 && ch != '"' && ch != '\\' {
			i += 1
			continue
		}
		width := 1
		if ch >= 0x80 {
			r: rune
			r, width = utf8.decode_rune_in_string(s[i:])
			if r != utf8.RUNE_ERROR || width != 1 {
				i += width
				continue
			}
		}
		strings.write_string(b, s[from:i])
		switch ch {
		case '"':  strings.write_string(b, `\"`)
		case '\\': strings.write_string(b, `\\`)
		case '\n': strings.write_string(b, `\n`)
		case '\r': strings.write_string(b, `\r`)
		case '\t': strings.write_string(b, `\t`)
		case 0x80 ..= 0xff: strings.write_rune(b, utf8.RUNE_ERROR)
		case: fmt.sbprintf(b, `\u%04x`, ch)
		}
		i += 1
		from = i
	}
	strings.write_string(b, s[from:])
	strings.write_byte(b, '"')
}

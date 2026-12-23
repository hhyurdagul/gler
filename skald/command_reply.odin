package skald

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
}

@(private)
Key_Press :: struct {
	key:  Key,
	mods: Mods,
}

@(private)
begin_pending :: proc(ui: ^UI, origin: Origin, result: string) -> ^Pending {
	arena := new(mem.Dynamic_Arena, ui.allocator)
	mem.dynamic_arena_init(arena, ui.allocator, ui.allocator)
	p := Pending{origin = origin, result = result, arena = arena}
	p.before = take_snapshot(ui, mem.dynamic_arena_allocator(arena))
	append(&ui.pending, p)
	return &ui.pending[len(ui.pending) - 1]
}

@(private)
free_pending :: proc(ui: ^UI, p: ^Pending) {
	mem.dynamic_arena_destroy(p.arena)
	free(p.arena, ui.allocator)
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
// reply (and every one after it) waits for the app again: returns true then.
@(private)
finish_pending :: proc(ui: ^UI) -> (waiting: bool) {
	if len(ui.pending) == 0 do return false
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	after: []Snap_Node
	done := 0
	defer {
		remove_range(&ui.pending, 0, done)
	}
	for &p in ui.pending {
		if p.next < len(p.keys) {
			press_pending_keys(ui, &p)
			after = nil
			if len(ui.events) > 0 do return true
		}
		if after == nil do after = take_snapshot(ui, context.temp_allocator)
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, `,"frame":%d,"result":`, ui.frame)
		write_json_string(&b, p.result)
		write_diff(&b, p.before, after)
		deliver(ui, p.origin, Reply{ok = true, body = strings.to_string(b)})
		free_pending(ui, &p)
		done += 1
	}
	return false
}

// `,"diff":[...]`: what changed from `before` to `after`.
@(private)
write_diff :: proc(b: ^strings.Builder, before, after: []Snap_Node) {
	strings.write_string(b, `,"diff":[`)
	for d, k in diff_snapshots(before, after, context.temp_allocator) {
		if k > 0 do strings.write_byte(b, ',')
		write_json_string(b, d)
	}
	strings.write_byte(b, ']')
}

@(private)
deliver :: proc(ui: ^UI, origin: Origin, reply: Reply) {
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
	b := strings.builder_make(context.temp_allocator)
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

// Every node, or `roots` and their subtrees, as indented text.
@(private)
tree_text :: proc(ui: ^UI, roots: []Node) -> string {
	if roots == nil do return snapshot_text(ui, context.temp_allocator)
	nodes := take_snapshot(ui, context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	wanted := make(map[string]struct{}, context.temp_allocator)
	for r in roots do wanted[node_key(ui, r.index)] = {}
	for k := 0; k < len(nodes); k += 1 {
		if nodes[k].key not_in wanted do continue
		base := nodes[k].depth
		j := k
		for ; j < len(nodes) && (j == k || nodes[j].depth > base); j += 1 {
			for _ in 0 ..< nodes[j].depth - base do strings.write_string(&b, "  ")
			write_snap_line(&b, nodes[j])
			strings.write_byte(&b, '\n')
		}
		k = j - 1 // matches inside this subtree are in it already: not printed twice
	}
	return strings.to_string(b)
}

// `"frame":N,"size":[w,h],"nodes":[...]` for every node or only `only`'s.
@(private)
write_layout_fields :: proc(b: ^strings.Builder, ui: ^UI, only: []Node) {
	nodes := take_snapshot(ui, context.temp_allocator)
	wanted: map[string]struct{}
	if only != nil {
		wanted = make(map[string]struct{}, context.temp_allocator)
		for n in only do wanted[node_key(ui, n.index)] = {}
	}
	fmt.sbprintf(b, `"frame":%d,"size":[%v,%v],"nodes":[`, ui.frame, ui.size.x, ui.size.y)
	first := true
	for n in nodes {
		if only != nil && n.key not_in wanted do continue
		if !first do strings.write_byte(b, ',')
		first = false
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
	strings.write_byte(b, ']')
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
	for i := 0; i < len(s); {
		ch := s[i]
		if ch >= 0x80 {
			r, width := utf8.decode_rune_in_string(s[i:])
			if r == utf8.RUNE_ERROR && width == 1 {
				strings.write_rune(b, utf8.RUNE_ERROR)
			} else {
				strings.write_string(b, s[i:i + width])
			}
			i += width
			continue
		}
		i += 1
		switch ch {
		case '"':  strings.write_string(b, `\"`)
		case '\\': strings.write_string(b, `\\`)
		case '\n': strings.write_string(b, `\n`)
		case '\r': strings.write_string(b, `\r`)
		case '\t': strings.write_string(b, `\t`)
		case:
			if ch < 0x20 {
				fmt.sbprintf(b, `\u%04x`, ch)
			} else {
				strings.write_byte(b, ch)
			}
		}
	}
	strings.write_byte(b, '"')
}

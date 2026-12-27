package gler

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:strconv"
import "core:strings"
import css "css"

// One node as an agent sees it. Strings are copies, so a snapshot stays valid
// after the tree changes.
Snap_Node :: struct {
	key:         string, // "#id", or a path like "#root/row[1]" for nodes without an id
	depth:       int,
	kind:        Kind,
	classes:     []string,
	text:        string, // inputs: the value
	placeholder: string,
	tooltip:     string, // the node's tooltip text (not diffed)
	states:      Snap_States,
	action:      string,
	info:        string, // kind-specific detail (a slider's range and step), then what the app said for assistive technology (a11y_info); not diffed
	caret:       string, // focused input: "caret=N" or "selection=A-B" (in characters); not diffed
	rect:        [4]i32, // x, y, w, h (rounded), in the window
	layout_rect: [4]i32, // the rect without ancestors' scrolling: what diffs compare
	scroll:      [2]i32, // scroll containers: offset and how far it can go
	scroll_max:  [2]i32,
	node:        Node, // which node it is: its key can change as its siblings do
}

Snap_State :: enum u8 {
	Hidden,
	Clipped, // laid out, but scrolled out of view or outside the window
	Disabled,
	Hover,
	Active,
	Focus,
	Checked,
	Broken,    // an image that could not be loaded
	Animating, // CSS transitions are running on it
	Open,      // an open dialog or dropdown
	Read_Only, // a read-only field (set_read_only)
	Indeterminate, // a checkbox neither checked nor not (set_indeterminate)
}
Snap_States :: bit_set[Snap_State; u16]

@(private)
SNAP_STATE_NAMES := [Snap_State]string {
	.Hidden   = "hidden",
	.Clipped  = "clipped",
	.Disabled = "disabled",
	.Hover    = "hover",
	.Active   = "active",
	.Focus    = "focus",
	.Checked  = "checked",
	.Broken   = "broken",
	.Animating = "animating",
	.Open      = "open",
	.Read_Only = "read-only",
	.Indeterminate = "indeterminate",
}

// Captures the tree after bringing it up to date. The nodes (and every
// string in them) are allocated with `allocator`, `context.allocator` by
// default: a snapshot is kept to compare with a later one, and the caller
// frees it, strings included.
// Internal: may change in any release.
take_snapshot :: proc(ui: ^UI, allocator := context.allocator) -> []Snap_Node {
	return snapshot_with(ui, {allocator = allocator})
}

// take_snapshot into an arena: its strings share blocks.
@(private)
snapshot_in :: proc(ui: ^UI, arena: runtime.Allocator) -> []Snap_Node {
	return snapshot_with(ui, {allocator = arena, packed = true})
}

// Where a snapshot's strings go: one allocation each, which the caller can
// free one by one, or packed in blocks of an arena (a large tree has tens of
// thousands of them, twice a command).
@(private)
Snap_Keep :: struct {
	allocator: runtime.Allocator,
	packed:    bool,
	rest:      []u8, // of the last block
}

@(private = "file")
snap_bytes :: proc(k: ^Snap_Keep, n: int) -> []u8 {
	BLOCK :: 4096
	if n > BLOCK / 4 || !k.packed do return make([]u8, n, k.allocator)
	if n > len(k.rest) do k.rest, _ = mem.alloc_bytes_non_zeroed(BLOCK, align_of(string), k.allocator)
	out := k.rest[:n]
	k.rest = k.rest[n:]
	return out
}

@(private = "file")
snap_string :: proc(k: ^Snap_Keep, parts: ..string) -> string {
	n := 0
	for p in parts do n += len(p)
	if n == 0 do return ""
	out := snap_bytes(k, n)
	at := 0
	for p in parts do at += copy(out[at:], p)
	return string(out)
}

@(private = "file")
snap_classes :: proc(k: ^Snap_Keep, classes: []string) -> []string {
	if len(classes) == 0 do return nil
	out := make([]string, len(classes), k.allocator)
	for c, j in classes do out[j] = snap_string(k, c)
	return out
}

@(private = "file")
snapshot_with :: proc(ui: ^UI, keep: Snap_Keep) -> []Snap_Node {
	keep := keep
	update(ui)
	// As many as there are nodes, at most: one array, not every doubling of
	// it left behind in an arena allocator (a large tree takes megabytes).
	out := make([dynamic]Snap_Node, 0, len(ui.nodes), keep.allocator)
	memo := tree_memo(ui)
	defer tree_memo_free(&memo)
	snap_node(ui, ui.root, snap_string(&keep, "window"), 0, false, &out, &keep, &memo)
	return out[:]
}

// Node `i` and its subtree, in document order.
@(private)
snap_node :: proc(ui: ^UI, i: u32, key: string, depth: int, parent_hidden: bool, out: ^[dynamic]Snap_Node, keep: ^Snap_Keep, memo: ^Tree_Memo) {
	is_hidden := parent_hidden || ui.nodes[i].style.display == .None
	append(out, snap_one(ui, i, key, depth, is_hidden, keep, memo))
	counts: [Kind]int
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if is_generated(ui, c) do continue // part of its element
		kind := ui.nodes[c].kind
		child_key: string
		if ui.nodes[c].id != "" {
			child_key = snap_string(keep, "#", ui.nodes[c].id)
		} else {
			buf: [20]u8
			child_key = snap_string(keep, key, "/", KIND_NAMES[kind], "[", strconv.write_int(buf[:], i64(counts[kind]), 10), "]")
		}
		if counts_in_key(ui, c, kind) do counts[kind] += 1
		snap_node(ui, c, child_key, depth + 1, is_hidden, out, keep, memo)
	}
}

// The states of node `i` (`is_hidden`: it does not show, as `hidden` has it).
@(private)
node_states :: proc(ui: ^UI, i: u32, is_hidden: bool, memo: ^Tree_Memo = nil) -> Snap_States {
	flags := ui.nodes[i].flags
	states: Snap_States
	if is_hidden || ui.nodes[i].style.visibility == .Hidden do states += {.Hidden} // children of visibility:hidden may show
	if shows_disabled(ui, i) do states += {.Disabled}
	// :hover and :active apply to ancestors too (CSS); report only the deepest node to keep diffs readable.
	child_flags: Node_Flags
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do child_flags += ui.nodes[c].flags
	if .Hover in flags && .Hover not_in child_flags do states += {.Hover}
	if .Active in flags && .Active not_in child_flags do states += {.Active}
	if .Focus in flags do states += {.Focus}
	if .Checked in flags do states += {.Checked}
	if .Indeterminate in flags do states += {.Indeterminate}
	if ui.nodes[i].kind == .Image && (ui.nodes[i].image == nil || ui.nodes[i].image.w == 0) do states += {.Broken}
	if ui.nodes[i].transitions > 0 || ui.nodes[i].animating > 0 do states += {.Animating}
	if .Open in flags || live(ui, ui.open_dropdown) == i || (ui.nodes[i].kind == .Menu_Item && submenu_open(ui, i)) do states += {.Open}
	if field_opts(ui, i).read_only do states += {.Read_Only}
	r := ui.nodes[i].rect
	if !is_hidden && r.w > 0 && r.h > 0 {
		if _, shown := aim_point(ui, i, memo); !shown do states += {.Clipped} // as click finds it (transforms too)
	}
	return states
}

// Node `i` alone; `is_hidden`: it does not show (display: none on it or an
// ancestor).
@(private)
snap_one :: proc(ui: ^UI, i: u32, key: string, depth: int, is_hidden: bool, keep: ^Snap_Keep, memo: ^Tree_Memo = nil) -> Snap_Node {
	states := node_states(ui, i, is_hidden, memo)
	// A password field's value shows as its mask, here too; an editable
	// paragraph's is its spans'.
	opts := field_opts(ui, i)
	flags := ui.nodes[i].flags
	value := masked(ui, ui.nodes[i].text) if opts.password else content_text(ui, i) if opts.rich else ui.config.title if i == ui.root else ui.nodes[i].text
	r := ui.nodes[i].rect
	lr := r
	scrolled := ancestor_scroll(ui, i, memo)
	lr.x += scrolled.x
	lr.y += scrolled.y
	caret: string
	if i == live(ui, ui.focused) && is_editor(ui, i) && !in_document_selection(ui, i) {
		c := strings.rune_count(value[:shown_offset(ui, i, int(ui.nodes[i].caret))])
		a := strings.rune_count(value[:shown_offset(ui, i, int(ui.nodes[i].anchor))])
		caret = fmt.aprintf("caret=%d", c, allocator = keep.allocator) if c == a else fmt.aprintf("selection=%d-%d", min(a, c), max(a, c), allocator = keep.allocator)
	} else if in_text_selection(ui, i) && ui.nodes[i].caret != ui.nodes[i].anchor {
		text := content_text(ui, i) // a paragraph's spans' too
		c := strings.rune_count(text[:min(int(ui.nodes[i].caret), len(text))])
		a := strings.rune_count(text[:min(int(ui.nodes[i].anchor), len(text))])
		caret = fmt.aprintf("selection=%d-%d", min(a, c), max(a, c), allocator = keep.allocator)
	}
	// The kind's detail, then what the app said for assistive technology.
	info := a11y_info(ui, i)
	kind_info: string
	if ui.nodes[i].kind == .Slider do kind_info = slider_info(ui, i, context.temp_allocator)
	if ui.nodes[i].kind == .List || .List_Row in flags do kind_info = list_info(ui, i, context.temp_allocator)
	switch {
	case kind_info != "" && info != "": info = snap_string(keep, kind_info, " ", info)
	case kind_info != "":               info = snap_string(keep, kind_info)
	case info != "":                    info = snap_string(keep, info)
	}
	return Snap_Node {
		key = key,
		depth = depth,
		kind = ui.nodes[i].kind,
		classes = snap_classes(keep, ui.nodes[i].classes[:]),
		text = snap_string(keep, value),
		placeholder = snap_string(keep, node_ext(ui, i).placeholder),
		tooltip = snap_string(keep, ui.nodes[i].tooltip),
		states = states,
		action = snap_string(keep, ui.nodes[i].action.name),
		info = info,
		caret = caret,
		rect = round_rect(r),
		layout_rect = round_rect(lr),
		scroll = {round_px(ui.nodes[i].scroll.x), round_px(ui.nodes[i].scroll.y)},
		scroll_max = {round_px(ui.nodes[i].scroll_max.x), round_px(ui.nodes[i].scroll_max.y)},
		node = handle(ui, i),
	}
}

@(private)
round_rect :: proc(r: Rect) -> [4]i32 {
	return {round_px(r.x), round_px(r.y), round_px(r.w), round_px(r.h)}
}

@(private = "file")
round_px :: #force_inline proc(x: f32) -> i32 {
	n := i32(x)
	return n if f32(n) == x else i32(math.round(x)) // (most are whole already)
}

// The snapshot as an indented text tree:
//
//	window "Counter" 360x220 frame=3
//	  col #root [0,0 360x220]
//	    button #inc "+" hover action=Increment [196,128 48x35]
//
// The string is allocated with `allocator` (`context.allocator` by default:
// the caller frees it).
snapshot_text :: proc(ui: ^UI, allocator := context.allocator) -> string {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == context.temp_allocator)
	update(ui)
	b := strings.builder_make(allocator)
	r := round_rect(ui.nodes[ui.root].rect)
	fmt.sbprintf(&b, "window %q %vx%v frame=%v\n", ui.config.title, r[2], r[3], ui.frame)
	w := tree_writer(ui, &b)
	defer tree_writer_free(&w)
	append(&w.path, "window")
	write_children(&w, ui.root, 0, 1, -1, undisplayed(ui, ui.root))
	return strings.to_string(b)
}

@(private)
Tree_Writer :: struct {
	ui:    ^UI,
	b:     ^strings.Builder,
	path:  [dynamic]u8, // ends in the key of the node being written
	memo:  Tree_Memo,
	json:  bool, // `dump`: an object a node, not a line
}

@(private)
tree_writer :: proc(ui: ^UI, b: ^strings.Builder, json := false) -> Tree_Writer {
	return {ui = ui, b = b, path = make([dynamic]u8, ui.allocator), memo = tree_memo(ui), json = json}
}

@(private)
tree_writer_free :: proc(w: ^Tree_Writer) {
	delete(w.path)
	tree_memo_free(&w.memo)
}

// Node `i`, whose key is `path[at:]`, and what is under it, a line each,
// indented `level` times; `left` >= 0: at most that many levels below it, a
// node whose own are left out ending in how many those are (`(+12)`). A line
// is written as its node is looked at, so the text is all a large tree takes.
@(private)
write_subtree :: proc(w: ^Tree_Writer, i: u32, at, level, left: int, is_hidden: bool) {
	if w.json {
		if level > 0 do strings.write_byte(w.b, ',')
	} else {
		for _ in 0 ..< level do strings.write_string(w.b, "  ")
	}
	{
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = w.b.buf.allocator == context.temp_allocator)
		keep := Snap_Keep{allocator = context.temp_allocator}
		n := snap_one(w.ui, i, string(w.path[at:]), level, is_hidden, &keep, &w.memo)
		if w.json do write_layout_node(w.b, n)
		else do write_snap_line(w.b, n)
	}
	if w.json {
		write_children(w, i, at, level + 1, -1, is_hidden)
		return
	}
	if left == 0 {
		if n := count_below(w.ui, i); n > 0 do fmt.sbprintf(w.b, " (+%d)", n)
		strings.write_byte(w.b, '\n')
		return
	}
	strings.write_byte(w.b, '\n')
	write_children(w, i, at, level + 1, left - 1, is_hidden)
}

@(private = "file")
write_children :: proc(w: ^Tree_Writer, i: u32, at, level, left: int, is_hidden: bool) {
	ui := w.ui
	counts: [Kind]int
	end := len(w.path)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if is_generated(ui, c) do continue // part of its element
		kind := ui.nodes[c].kind
		start := at
		if ui.nodes[c].id != "" {
			start = end
			append(&w.path, "#")
			append(&w.path, ui.nodes[c].id)
		} else {
			buf: [20]u8
			append(&w.path, "/")
			append(&w.path, KIND_NAMES[kind])
			append(&w.path, "[")
			append(&w.path, strconv.write_int(buf[:], i64(counts[kind]), 10))
			append(&w.path, "]")
		}
		if counts_in_key(ui, c, kind) do counts[kind] += 1
		write_subtree(w, c, start, level, left, is_hidden || ui.nodes[c].style.display == .None)
		resize(&w.path, end)
	}
}

// Whether node `i` or what it is in is `display: none`.
@(private)
undisplayed :: proc(ui: ^UI, i: u32) -> bool {
	for n := i; n != 0; n = ui.nodes[n].parent do if ui.nodes[n].style.display == .None do return true
	return false
}

// How many nodes the tree shows below node `i`.
@(private = "file")
count_below :: proc(ui: ^UI, i: u32) -> (n: int) {
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do if !is_generated(ui, c) do n += 1 + count_below(ui, c)
	return
}

// Snapshot key of node `i`: "#id", or a path from the nearest ancestor with an id.
// "none" for the sentinel node 0 (a hit test that found nothing, a lookup that
// failed), and for the top of a subtree that is not in the window.
@(private)
node_key :: proc(ui: ^UI, i: u32) -> string {
	if i == 0 do return "none"
	if i == ui.root do return "window"
	if ui.nodes[i].id != "" do return strings.concatenate({"#", ui.nodes[i].id}, context.temp_allocator)
	kind := ui.nodes[i].kind
	index := 0
	for s := ui.nodes[i].prev_sibling; s != 0; s = ui.nodes[s].prev_sibling do if counts_in_key(ui, s, kind) do index += 1
	return fmt.tprintf("%s/%s[%d]", node_key(ui, ui.nodes[i].parent), KIND_NAMES[kind], index)
}

// Whether sibling `s` counts among the `kind` nodes of a key path: not
// generated content, and not the window's title bar (keyed `#titlebar`),
// so an app's rows have the same keys in a window as in `APP run`, which
// has no bar.
@(private)
counts_in_key :: proc(ui: ^UI, s: u32, kind: Kind) -> bool {
	return ui.nodes[s].kind == kind && !is_generated(ui, s) && s != live(ui, ui.titlebar)
}

// A node key, not a CSS selector: CSS selectors never contain '/'.
@(private)
is_key_path :: proc(s: string) -> bool {
	return s == "window" || strings.contains_rune(s, '/')
}

// The node with key `key` (see node_key), 0 when no node has it; `err` when
// it is not a key.
@(private)
resolve_key :: proc(ui: ^UI, key: string) -> (u32, string) {
	parts := strings.split(key, "/", context.temp_allocator)
	i: u32
	switch {
	case parts[0] == "window":
		i = ui.root
	case strings.has_prefix(parts[0], "#"):
		id, ok := ui.ids[parts[0][1:]]
		if !ok do return 0, ""
		i = id
	case:
		return 0, fmt.tprintf("bad key '%s': starts with #id or window", key)
	}
	for part in parts[1:] {
		open := strings.index_byte(part, '[')
		if open < 0 || !strings.has_suffix(part, "]") do return 0, fmt.tprintf("bad key '%s': '%s' is not kind[n]", key, part)
		name, num := part[:open], part[open + 1:len(part) - 1]
		kind, known := Kind(0), false
		for k_name, k in KIND_NAMES do if k_name == name {
			kind, known = k, true
		}
		n, num_ok := strconv.parse_int(num)
		if !known || !num_ok || n < 0 do return 0, fmt.tprintf("bad key '%s': '%s' is not kind[n]", key, part)
		next: u32
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			if !counts_in_key(ui, c, kind) do continue
			if n == 0 {
				next = c
				break
			}
			n -= 1
		}
		if next == 0 do return 0, ""
		i = next
	}
	return i, ""
}

// One snapshot line for node `i`.
@(private)
node_line :: proc(ui: ^UI, i: u32) -> string {
	b := strings.builder_make(context.temp_allocator)
	keep := Snap_Keep{allocator = context.temp_allocator}
	write_snap_line(&b, snap_one(ui, i, node_key(ui, i), 0, hidden(ui, i), &keep))
	return strings.to_string(b)
}

@(private)
write_snap_line :: proc(b: ^strings.Builder, n: Snap_Node) {
	strings.write_string(b, KIND_NAMES[n.kind])
	if strings.has_prefix(n.key, "#") {
		strings.write_byte(b, ' ')
		strings.write_string(b, n.key)
	}
	for c in n.classes {
		strings.write_string(b, " .")
		strings.write_string(b, c)
	}
	if shows_text(n.kind) do fmt.sbprintf(b, " %q", n.text)
	if n.kind == .Image do fmt.sbprintf(b, " src=%q", n.text)
	if n.placeholder != "" do fmt.sbprintf(b, " placeholder=%q", n.placeholder)
	if n.tooltip != "" do fmt.sbprintf(b, " tooltip=%q", n.tooltip)
	if n.info != "" {
		strings.write_byte(b, ' ')
		strings.write_string(b, n.info)
	}
	for s in n.states {
		strings.write_byte(b, ' ')
		strings.write_string(b, SNAP_STATE_NAMES[s])
	}
	if n.caret != "" {
		strings.write_byte(b, ' ')
		strings.write_string(b, n.caret)
	}
	if n.action != "" do fmt.sbprintf(b, " action=%s", n.action)
	if n.scroll_max != {} do fmt.sbprintf(b, " scroll=%v,%v/%v,%v", n.scroll[0], n.scroll[1], n.scroll_max[0], n.scroll_max[1])
	strings.write_byte(b, ' ')
	write_box(b, n.rect)
}

// `[x,y wxh]`. (Not through fmt: a large tree has thousands.)
@(private)
write_box :: proc(b: ^strings.Builder, r: [4]i32) {
	BEFORE := [4]u8{'[', ',', ' ', 'x'}
	for v, k in r {
		strings.write_byte(b, BEFORE[k])
		buf: [20]u8
		strings.write_string(b, strconv.write_int(buf[:], i64(v), 10))
	}
	strings.write_byte(b, ']')
}

// Human-readable changes between two snapshots, one per line, allocated with
// `allocator` (`context.allocator` by default: the caller frees them).
// Internal: may change in any release.
diff_snapshots :: proc(before, after: []Snap_Node, allocator := context.allocator) -> []string {
	out := make([dynamic]string, allocator)
	// Mostly the tree is as it was: only between the first and the last node
	// that is not is there anything to look up.
	least := min(len(before), len(after))
	first, last := 0, 0 // how many match from the start and from the end
	for first < least && before[first].key == after[first].key do first += 1
	for last < least - first && before[len(before) - 1 - last].key == after[len(after) - 1 - last].key do last += 1
	old := make(map[string]int, context.temp_allocator)
	for n, i in before[first:len(before) - last] do old[n.key] = first + i
	seen := make(map[string]struct{}, context.temp_allocator)

	for n, k in after {
		i, existed := k, true
		if k >= len(after) - last {
			i += len(before) - len(after)
		} else if k >= first {
			seen[n.key] = {}
			i, existed = old[n.key]
		}
		if !existed {
			b := strings.builder_make(allocator)
			strings.write_string(&b, "added ")
			write_snap_line(&b, n)
			if !strings.has_prefix(n.key, "#") do fmt.sbprintf(&b, " at %s", n.key)
			append(&out, strings.to_string(b))
			continue
		}
		o := before[i]
		if o.text != n.text do append(&out, fmt.aprintf("%s text %q → %q", n.key, o.text, n.text, allocator = allocator))
		for s in n.states - o.states do append(&out, fmt.aprintf("%s +%s", n.key, SNAP_STATE_NAMES[s], allocator = allocator))
		for s in o.states - n.states do append(&out, fmt.aprintf("%s -%s", n.key, SNAP_STATE_NAMES[s], allocator = allocator))
		if !same_strings(o.classes, n.classes) {
			append(&out, fmt.aprintf("%s class %q → %q", n.key, strings.join(o.classes, " ", context.temp_allocator), strings.join(n.classes, " ", context.temp_allocator), allocator = allocator))
		}
		if o.action != n.action do append(&out, fmt.aprintf("%s action %s → %s", n.key, o.action, n.action, allocator = allocator))
		if o.scroll != n.scroll {
			append(&out, fmt.aprintf("%s scroll %v,%v → %v,%v", n.key, o.scroll[0], o.scroll[1], n.scroll[0], n.scroll[1], allocator = allocator))
		}
		// Moving because an ancestor scrolled is reported once, as that scroll.
		if o.layout_rect != n.layout_rect {
			b := strings.builder_make(0, len(n.key) + 64, allocator)
			strings.write_string(&b, n.key)
			strings.write_string(&b, " rect ")
			write_box(&b, o.rect)
			strings.write_string(&b, " → ")
			write_box(&b, n.rect)
			append(&out, strings.to_string(b))
		}
	}
	for n in before[first:len(before) - last] {
		if n.key not_in seen do append(&out, fmt.aprintf("removed %s", n.key, allocator = allocator))
	}
	return out[:]
}

@(private)
same_strings :: proc(a, b: []string) -> bool {
	if len(a) != len(b) do return false
	for s, i in a do if s != b[i] do return false
	return true
}

// Explains how `node` got its style and box: matched rules in cascade order,
// the declaration behind each property, inherited values and the box model.
// The text is allocated with `allocator` (`context.allocator` by default: the
// caller frees it).
explain :: proc(ui: ^UI, node: Node, allocator := context.allocator, loc := #caller_location) -> string {
	return explain_as(ui, node, false, allocator, loc)
}

// `explain` as one JSON object: `node` (its tree line), `rules`
// (`sheet`, `line`, `selector`), `declarations` (`name`, `value`,
// `important`, `sheet`, `line`, `selector`), `computed` (colors, border,
// font, flex and size values, as strings or numbers) and `box` (`margin`,
// `border`, `padding` as top, right, bottom, left; `content`, `preferred`
// and `content_based` as width, height). A node that left the tree in the
// update gives `{"removed":true}`.
explain_json :: proc(ui: ^UI, node: Node, allocator := context.allocator, loc := #caller_location) -> string {
	return explain_as(ui, node, true, allocator, loc)
}

@(private)
explain_as :: proc(ui: ^UI, node: Node, as_json: bool, allocator: runtime.Allocator, loc: runtime.Source_Code_Location) -> string {
	i := index_of(ui, node, loc)
	update(ui)
	// The update can remove the node (a refreshed list's row) and give its
	// slot to another: explain none.
	if !is_valid(ui, node) do return strings.clone(`{"removed":true}` if as_json else "removed: the node left the tree in the update before it could be explained\n", allocator)
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == context.temp_allocator)
	// Cascading the chain again is a look, not a restyle: the counters (and
	// the units the cascade reads, such as the root's font size) stay as the
	// real cascade left them.
	cascades, units := ui.cascades, ui.units
	defer {
		ui.cascades = cascades
		ui.units = units
	}

	// Rebuild the custom-property environment along the ancestor chain.
	chain := make([dynamic]u32, context.temp_allocator)
	for n := ui.nodes[i].parent; n != 0; n = ui.nodes[n].parent do append(&chain, n)
	env := new(Var_Env, context.temp_allocator)
	#reverse for a in chain {
		next := new(Var_Env, context.temp_allocator)
		p := ui.nodes[a].parent
		parent_style := ui.nodes[p].style if p != 0 else nil
		cascade_node(ui, a, parent_style, env, next, nil)
		env = next
	}
	track: [Prop]Winner
	own_env: Var_Env
	p := ui.nodes[i].parent
	parent_style := ui.nodes[p].style if p != 0 else nil
	cascade_node(ui, i, parent_style, env, &own_env, &track)

	matches := make([dynamic]Match, context.temp_allocator)
	collect_matches(ui, i, &matches, env)

	rules := make([dynamic]^Match, context.temp_allocator)
	last_rule: ^css.Selector
	for &m in matches {
		if m.selector == last_rule do continue
		last_rule = m.selector
		append(&rules, &m)
	}
	decls := make([dynamic]Winner, context.temp_allocator)
	shown := make(map[^css.Declaration]struct{}, context.temp_allocator)
	for w in track {
		if w.decl == nil || w.decl in shown do continue
		shown[w.decl] = {}
		append(&decls, w)
	}

	s := ui.nodes[i].style
	families := make([dynamic]string, context.temp_allocator)
	list := ui.fonts.lists[int(s.font) if int(s.font) < len(ui.fonts.lists) else 0]
	for k in 0 ..< int(list.count) do append(&families, ui.fonts.families[list.ids[k]].name)
	r := ui.nodes[i].rect
	edges := laid_out_edges(ui, i)
	used := ui.nodes[i].edges
	fit := ui.nodes[i].fit
	cfit := ui.nodes[i].content_fit

	b := strings.builder_make(allocator)
	if as_json {
		quoted :: proc(b: ^strings.Builder, s: string) {write_json_string(b, s)}
		four :: proc(b: ^strings.Builder, v: [4]f32) {fmt.sbprintf(b, "[%v,%v,%v,%v]", v[0], v[1], v[2], v[3])}
		strings.write_string(&b, `{"node":`)
		quoted(&b, node_line(ui, i))
		strings.write_string(&b, `,"rules":[`)
		for m, k in rules {
			if k > 0 do strings.write_byte(&b, ',')
			strings.write_string(&b, `{"sheet":`)
			quoted(&b, m.sheet.name)
			fmt.sbprintf(&b, `,"line":%d,"selector":`, m.selector.compounds[0].line)
			quoted(&b, m.selector.text)
			strings.write_byte(&b, '}')
		}
		strings.write_string(&b, `],"declarations":[`)
		for w, k in decls {
			if k > 0 do strings.write_byte(&b, ',')
			strings.write_string(&b, `{"name":`)
			quoted(&b, w.decl.name)
			strings.write_string(&b, `,"value":`)
			quoted(&b, w.decl.value_text)
			fmt.sbprintf(&b, `,"important":%v,"sheet":`, w.decl.important)
			quoted(&b, w.sheet)
			fmt.sbprintf(&b, `,"line":%d,"selector":`, w.decl.line)
			quoted(&b, w.selector)
			strings.write_byte(&b, '}')
		}
		strings.write_string(&b, `],"computed":{"color":`)
		quoted(&b, color_hex(s.color))
		strings.write_string(&b, `,"background":`)
		quoted(&b, color_hex(s.background))
		strings.write_string(&b, `,"border_width":`)
		four(&b, s.border_width)
		strings.write_string(&b, `,"border_style":`)
		quoted(&b, border_styles_string(s.border_styles))
		strings.write_string(&b, `,"border_color":`)
		quoted(&b, border_colors_string(s.border_colors))
		fmt.sbprintf(&b, `,"opacity":%v,"font_family":[`, s.opacity)
		for f, k in families {
			if k > 0 do strings.write_byte(&b, ',')
			quoted(&b, f)
		}
		fmt.sbprintf(&b, `],"font_weight":%v,"font_size":%v,"text_align":`, s.font_weight, s.font_size)
		quoted(&b, fmt.tprintf("%v", s.text_align))
		strings.write_string(&b, `,"direction":`)
		quoted(&b, fmt.tprintf("%v", s.text_dir))
		strings.write_string(&b, `,"flex_direction":`)
		quoted(&b, fmt.tprintf("%v", s.direction))
		fmt.sbprintf(&b, `,"flex_grow":%v,"flex_shrink":%v,"flex_basis":`, s.flex_grow, s.flex_shrink)
		quoted(&b, length_string(ui, s.flex_basis))
		strings.write_string(&b, `,"align_self":`)
		quoted(&b, fmt.tprintf("%v", s.align_self))
		names := [?]string{"width", "height", "min_width", "min_height", "max_width", "max_height"}
		for l, k in ([?]Length{s.width, s.height, s.min_width, s.min_height, s.max_width, s.max_height}) {
			fmt.sbprintf(&b, `,"%s":`, names[k])
			quoted(&b, length_string(ui, l))
		}
		strings.write_string(&b, `},"box":{"margin":`)
		four(&b, used[MARGIN])
		strings.write_string(&b, `,"border":`)
		four(&b, s.border_width)
		strings.write_string(&b, `,"padding":`)
		four(&b, used[PADDING])
		fmt.sbprintf(&b, `,"content":[%v,%v],"preferred":[%v,%v],"content_based":[%v,%v]`, r.w - edges.x, r.h - edges.y, fit.x, fit.y, cfit.x, cfit.y)
		strings.write_string(&b, "}}") // the box, and the whole
		return strings.to_string(b)
	}

	strings.write_string(&b, node_line(ui, i))
	strings.write_string(&b, "\n\nrules, lowest to highest priority:\n")
	for m in rules do fmt.sbprintf(&b, "  %s:%d  %s\n", m.sheet.name, m.selector.compounds[0].line, m.selector.text)

	strings.write_string(&b, "\ndeclarations in effect:\n")
	for w in decls {
		important := " !important" if w.decl.important else ""
		fmt.sbprintf(&b, "  %s: %s%s  (%s:%d %s)\n", w.decl.name, w.decl.value_text, important, w.sheet, w.decl.line, w.selector)
	}

	strings.write_string(&b, "\ncomputed:\n")
	fmt.sbprintf(&b, "  color %s, background %s, border %s %s %s, opacity %v\n", color_hex(s.color), color_hex(s.background), sides(s.border_width), border_styles_string(s.border_styles), border_colors_string(s.border_colors), s.opacity)
	fmt.sbprintf(&b, "  font %s %v %vpx, text-align %v, direction %v\n", strings.join(families[:], ", ", context.temp_allocator), s.font_weight, s.font_size, s.text_align, s.text_dir)
	fmt.sbprintf(&b, "  flex: direction %v, grow %v, shrink %v, basis %s, align-self %v\n", s.direction, s.flex_grow, s.flex_shrink, length_string(ui, s.flex_basis), s.align_self)
	fmt.sbprintf(&b, "  size %s x %s, min %s x %s, max %s x %s\n", length_string(ui, s.width), length_string(ui, s.height), length_string(ui, s.min_width), length_string(ui, s.min_height), length_string(ui, s.max_width), length_string(ui, s.max_height))

	strings.write_string(&b, "\nbox:\n")
	fmt.sbprintf(&b, "  margin %s | border %s | padding %s | content %vx%v\n", sides(used[MARGIN]), sides(s.border_width), sides(used[PADDING]), r.w - edges.x, r.h - edges.y)
	fmt.sbprintf(&b, "  preferred %vx%v, content-based %vx%v\n", fit.x, fit.y, cfit.x, cfit.y)
	return strings.to_string(b)
}

@(private)
color_hex :: proc(c: Color) -> string {
	if c[3] == 255 do return fmt.tprintf("#%02x%02x%02x", c[0], c[1], c[2])
	return fmt.tprintf("#%02x%02x%02x%02x", c[0], c[1], c[2], c[3])
}

@(private)
sides :: proc(v: [4]f32) -> string {
	return fmt.tprintf("%v %v %v %v", v[0], v[1], v[2], v[3])
}

// Border colors: one when all sides agree, else top right bottom left.
@(private)
border_colors_string :: proc(c: [4]Color) -> string {
	if c[0] == c[1] && c[1] == c[2] && c[2] == c[3] do return color_hex(c[0])
	return fmt.tprintf("%s %s %s %s", color_hex(c[0]), color_hex(c[1]), color_hex(c[2]), color_hex(c[3]))
}

// Border styles as CSS keywords, one when all sides agree.
@(private)
border_styles_string :: proc(st: [4]Border_Style) -> string {
	name :: proc(s: Border_Style) -> string {
		for o in PROP_INFO[.Border_Top_Style].options do if Border_Style(o.value) == s do return o.name
		return "none"
	}
	if st[0] == st[1] && st[1] == st[2] && st[2] == st[3] do return name(st[0])
	return fmt.tprintf("%s %s %s %s", name(st[0]), name(st[1]), name(st[2]), name(st[3]))
}

@(private)
length_string :: proc(ui: ^UI, l: Length) -> string {
	switch l.unit {
	case .Auto:    return INTRINSIC_NAMES[clamp(intrinsic(l), 0, len(INTRINSIC_NAMES) - 1)]
	case .Px:      return fmt.tprintf("%vpx", l.value)
	case .Percent: return fmt.tprintf("%v%%", l.value)
	case .Em:      return fmt.tprintf("%vem", l.value)
	case .Rem:     return fmt.tprintf("%vrem", l.value)
	case .Vw:      return fmt.tprintf("%vvw", l.value)
	case .Vh:      return fmt.tprintf("%vvh", l.value)
	case .Vmin:    return fmt.tprintf("%vvmin", l.value)
	case .Vmax:    return fmt.tprintf("%vvmax", l.value)
	case .Cqw, .Cqh, .Cqi, .Cqb, .Cqmin, .Cqmax: return fmt.tprintf("%v%s", l.value, CQ_UNIT_NAMES[l.unit])
	case .Calc:    return calc_string(ui, int(l.value))
	}
	return "?"
}

package skald

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"

// What a command's reply says it changed (docs/DRIVING.md, Replies), in few
// words: one line per node that changed, a subtree that went is one line, one
// that came shows what a person would read or use in it, and what only
// moved is counted. `diff_snapshots` has every change; the `diff` command
// gives that for the last reply.

@(private)
DIFF_LINES :: 40 // the most lines of nodes that changed, and of nodes that went
@(private)
DIFF_CAME :: 2400 // about the most bytes of what came
@(private)
DIFF_CAME_SUBTREE :: 1000 // ...of one subtree
@(private)
DIFF_FEW :: 3 // so many nodes that only moved, or removed siblings, are named one by one
@(private)
DIFF_TEXT :: 80 // bytes of a text shown whole

// States that follow from where a node is or what runs on it.
@(private)
MINOR_STATES :: Snap_States{.Clipped, .Animating}

@(private = "file")
Compact :: struct {
	before, after: []Snap_Node,
	old:           []i32,  // per `after` node: which one of `before` it is, -1: it is new
	out:           [dynamic]string,
	came:          int,    // bytes used of DIFF_CAME
	more_at:       string, // the parent of what came past them...
	more:          int,    // ...and how many nodes that was
	whole:         bool,   // nothing is left out or summed up
}

// The changes from `before` to `after`, compact. `whole` is false when
// something was left out or summed up. Temp-allocated.
@(private)
diff_compact :: proc(before, after: []Snap_Node) -> (lines: []string, whole: bool) {
	c := Compact{before = before, after = after, whole = true}
	c.out.allocator = context.temp_allocator
	kept := diff_match(&c)

	moved := make([dynamic]int, context.temp_allocator)
	minor := make([dynamic]int, context.temp_allocator)
	later := make([dynamic]int, context.temp_allocator)
	changed, unseen := 0, 0
	for k := 0; k < len(after); k += 1 {
		n := after[k]
		is_hidden := .Hidden in n.states
		if c.old[k] < 0 {
			end := subtree_end(after, k)
			if .Clipped in n.states do append(&later, k) // what shows comes first
			else do diff_came(&c, k, end, "added ")
			k = end - 1
			continue
		}
		o := before[c.old[k]]
		was_hidden := .Hidden in o.states
		switch {
		case was_hidden && is_hidden:
			// Nobody sees it: what changed in it is counted.
			if o.text != n.text || o.action != n.action || !same_strings(o.classes, n.classes) || (o.states ~ n.states) - MINOR_STATES != {} do unseen += 1
			continue
		case is_hidden:
			// Its subtree with it, but for what shows on its own (visibility).
			end := subtree_end(after, k)
			c.whole &&= end == k + 1
			count := 0
			for j in k ..< end do if .Hidden in after[j].states && c.old[j] >= 0 && .Hidden not_in before[c.old[j]].states do count += 1
			append(&c.out, fmt.tprintf("%s +hidden%s", n.key, nodes_count(count)))
			for k + 1 < end && (.Hidden in after[k + 1].states) do k += 1
			continue
		case was_hidden:
			end := subtree_end(after, k)
			diff_came(&c, k, end, "")
			k = end - 1
			continue
		}
		b := strings.builder_make(context.temp_allocator)
		if o.text != n.text && !write_text_change(&b, o.text, n.text) do c.whole = false
		flips := o.states ~ n.states
		if flips - MINOR_STATES != {} || strings.builder_len(b) > 0 do for s in flips {
			strings.write_string(&b, " +" if s in n.states else " -")
			strings.write_string(&b, SNAP_STATE_NAMES[s])
		}
		if !same_strings(o.classes, n.classes) {
			for s in n.classes do if !slice.contains(o.classes, s) do fmt.sbprintf(&b, " +.%s", s)
			for s in o.classes do if !slice.contains(n.classes, s) do fmt.sbprintf(&b, " -.%s", s)
		}
		if o.action != n.action do fmt.sbprintf(&b, " action %s → %s", o.action, n.action)
		if o.scroll != n.scroll do fmt.sbprintf(&b, " scroll %v,%v → %v,%v", o.scroll[0], o.scroll[1], n.scroll[0], n.scroll[1])
		if strings.builder_len(b) > 0 {
			changed += 1
			if changed <= DIFF_LINES do append(&c.out, strings.concatenate({n.key, strings.to_string(b)}, context.temp_allocator))
			if o.layout_rect != n.layout_rect do c.whole = false
			continue
		}
		if flips != {} do append(&minor, k)
		if o.layout_rect != n.layout_rect do append(&moved, k)
	}
	for k in later do diff_came(&c, k, subtree_end(after, k), "added ")
	if c.more > 0 do append(&c.out, fmt.tprintf("… %d more nodes added (tree %s)", c.more, c.more_at))
	if changed > DIFF_LINES do append(&c.out, fmt.tprintf("… %d more nodes changed", changed - DIFF_LINES))
	unseen += diff_gone(&c, kept)
	if len(minor) <= DIFF_FEW {
		for k in minor {
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, after[k].key)
			for s in after[k].states ~ before[c.old[k]].states do fmt.sbprintf(&b, " %s%s", "+" if s in after[k].states else "-", SNAP_STATE_NAMES[s])
			append(&c.out, strings.to_string(b))
		}
	} else {
		for s in MINOR_STATES {
			on, off := 0, 0
			for k in minor do if s in (after[k].states ~ before[c.old[k]].states) {
				if s in after[k].states do on += 1
				else do off += 1
			}
			if on > 0 do append(&c.out, fmt.tprintf("nodes +%s: %d", SNAP_STATE_NAMES[s], on))
			if off > 0 do append(&c.out, fmt.tprintf("nodes -%s: %d", SNAP_STATE_NAMES[s], off))
		}
	}
	if len(moved) <= DIFF_FEW {
		for k in moved {
			a, r := before[c.old[k]].rect, after[k].rect
			append(&c.out, fmt.tprintf("%s rect [%v,%v %vx%v] → [%v,%v %vx%v]", after[k].key, a[0], a[1], a[2], a[3], r[0], r[1], r[2], r[3]))
		}
	} else {
		append(&c.out, fmt.tprintf("nodes moved or resized: %d", len(moved)))
	}
	if unseen > 0 do append(&c.out, fmt.tprintf("hidden nodes changed: %d", unseen))
	c.whole &&= changed <= DIFF_LINES && len(moved) <= DIFF_FEW && len(minor) <= DIFF_FEW && unseen == 0
	return c.out[:], c.whole
}

// Finds each node of `after` in `before`: the node itself, or (when the app
// built it anew) the one that had its key. Returns which of `before` are
// still there.
@(private = "file")
diff_match :: proc(c: ^Compact) -> (kept: []bool) {
	c.old = make([]i32, len(c.after), context.temp_allocator)
	kept = make([]bool, len(c.before), context.temp_allocator)
	// Mostly the tree is as it was: only from where it is not is there
	// anything to look up.
	same := 0
	for same < min(len(c.before), len(c.after)) && c.before[same].node == c.after[same].node {
		c.old[same] = i32(same)
		kept[same] = true
		same += 1
	}
	top := 0
	for n in c.before[same:] do top = max(top, int(n.node.index))
	at := make([]i32, top + 1, context.temp_allocator) // by node index: which of `before`, plus one
	for n, j in c.before[same:] do at[n.node.index] = i32(same + j + 1)
	missing := false
	for n, k in c.after[same:] {
		j := at[n.node.index] - 1 if int(n.node.index) <= top else -1
		if j >= 0 && c.before[j].node != n.node do j = -1
		c.old[same + k] = j
		if j >= 0 do kept[j] = true
		else do missing = true
	}
	if !missing do return
	by_key := make(map[string]int, context.temp_allocator)
	for n, j in c.before do if !kept[j] do by_key[n.key] = j
	for k := 0; k < len(c.after); k += 1 {
		if c.old[k] >= 0 do continue
		n := c.after[k]
		j, was := by_key[n.key]
		// A list's row that shows another item is another row.
		if was && !kept[j] && c.before[j].kind == n.kind && row_index(c.before[j]) == row_index(n) {
			c.old[k] = i32(j)
			kept[j] = true
		} else {
			k = subtree_end(c.after, k) - 1 // what is under a new node is new with it
		}
	}
	return
}

// The `index=N` of a list's row, "" for another node.
@(private = "file")
row_index :: proc(n: Snap_Node) -> string {
	if !strings.has_prefix(n.info, "index=") do return ""
	end := strings.index_byte(n.info, ' ')
	return n.info[:end] if end >= 0 else n.info
}

// Where the subtree of `nodes[k]` ends.
@(private)
subtree_end :: proc(nodes: []Snap_Node, k: int) -> int {
	end := k + 1
	for end < len(nodes) && nodes[end].depth > nodes[k].depth do end += 1
	return end
}

// The key of the parent of `nodes[k]`.
@(private = "file")
parent_key :: proc(nodes: []Snap_Node, k: int) -> string {
	for j := k - 1; j >= 0; j -= 1 do if nodes[j].depth < nodes[k].depth do return nodes[j].key
	return nodes[k].key
}

// The subtree `after[k:end]` came: its root, and under it what can be
// operated, has an id or says something. Plain texts go on the line of what
// holds them.
@(private = "file")
diff_came :: proc(c: ^Compact, k, end: int, prefix: string) {
	nodes := c.after[k:end]
	// Rows a list keeps ready past its edges are nothing to read yet.
	if c.came >= DIFF_CAME || (.Clipped in c.after[k].states && row_index(c.after[k]) != "") {
		if c.more == 0 do c.more_at = parent_key(c.after, k)
		c.more += len(nodes)
		c.whole = false
		return
	}
	shown := 0
	for n in nodes do if .Hidden not_in n.states do shown += 1
	if len(nodes) > 1 do c.whole = false
	root := nodes[0]
	b := strings.builder_make(context.temp_allocator)
	if prefix != "" {
		strings.write_string(&b, prefix)
		write_came(&b, root, true)
	} else {
		fmt.sbprintf(&b, "%s -hidden", root.key)
		if root.text != "" && shows_text(root.kind) {
			strings.write_byte(&b, ' ')
			write_clipped(&b, root.text)
		}
	}
	strings.write_string(&b, nodes_count(shown if shown > 0 else len(nodes)))

	bytes := 0
	flush :: proc(c: ^Compact, b: ^strings.Builder, bytes: ^int) {
		bytes^ += strings.builder_len(b^)
		c.came += strings.builder_len(b^)
		append(&c.out, strings.to_string(b^))
		b^ = strings.builder_make(context.temp_allocator)
	}
	above := make([dynamic]int, context.temp_allocator) // the depths of the lines the next is under
	line := root.depth // ...and the depth of the last one, whose texts follow it
	left := 0
	cut := false
	for n in nodes[1:] {
		if .Hidden in n.states do continue
		if cut || (.Clipped in (n.states - root.states) && row_index(root) == "") {
			left += 1
			continue
		}
		if !tells(n) do continue
		for len(above) > 0 && above[len(above) - 1] >= n.depth do pop(&above)
		under := above[len(above) - 1] if len(above) > 0 else root.depth
		joins := plain_text(n) && line == under
		if !joins && bytes + strings.builder_len(b) >= DIFF_CAME_SUBTREE {
			cut = true
			left += 1
			continue
		}
		if joins {
			strings.write_byte(&b, ' ')
			write_clipped(&b, n.text)
			continue
		}
		flush(c, &b, &bytes)
		for _ in 0 ..= len(above) do strings.write_string(&b, "  ")
		write_came(&b, n, false, root.states & {.Clipped})
		if plain_text(n) {
			line = under // the texts after it go on this line
		} else {
			append(&above, n.depth)
			line = n.depth
		}
	}
	flush(c, &b, &bytes)
	if left > 0 do append(&c.out, fmt.tprintf("  … %d more nodes (tree %s)", left, root.key))
}

@(private = "file")
has_id :: proc(n: Snap_Node) -> bool {
	return strings.has_prefix(n.key, "#") && strings.index_byte(n.key, '/') < 0
}

// A text with nothing to it but its words.
@(private = "file")
plain_text :: proc(n: Snap_Node) -> bool {
	return (n.kind == .Text || is_span(n.kind)) && n.kind != .Link && !has_id(n) && n.action == "" && n.info == ""
}

// Whether a node that came has something for its reader: it can be operated,
// has a name to find it by, or says something.
@(private = "file")
tells :: proc(n: Snap_Node) -> bool {
	return is_control(n.kind) || n.action != "" || has_id(n) || n.info != "" || (n.text != "" && shows_text(n.kind))
}

// A node that came: a tree line without its box, but with the key to operate
// it by. The root has its classes and box too. States in `said` are its
// root's, not told again.
@(private = "file")
write_came :: proc(b: ^strings.Builder, n: Snap_Node, root: bool, said := Snap_States{}) {
	switch {
	case has_id(n): fmt.sbprintf(b, "%s %s", KIND_NAMES[n.kind], n.key)
	case root || is_control(n.kind) || n.action != "": strings.write_string(b, n.key)
	case: strings.write_string(b, KIND_NAMES[n.kind])
	}
	is_row := row_index(n) != ""
	if root do for s in n.classes do if !is_row || s != "list-row" do fmt.sbprintf(b, " .%s", s)
	if (n.text != "" && shows_text(n.kind)) || is_field(n.kind) {
		strings.write_byte(b, ' ')
		write_clipped(b, n.text)
	}
	if n.placeholder != "" {
		strings.write_string(b, " placeholder=")
		write_clipped(b, n.placeholder)
	}
	if n.text == "" && n.tooltip != "" {
		strings.write_string(b, " tooltip=")
		write_clipped(b, n.tooltip)
	}
	if n.info != "" do fmt.sbprintf(b, " %s", n.info)
	for s in n.states - said do fmt.sbprintf(b, " %s", SNAP_STATE_NAMES[s])
	if n.action != "" do fmt.sbprintf(b, " action=%s", n.action)
	if root && !is_row do fmt.sbprintf(b, " [%v,%v %vx%v]", n.rect[0], n.rect[1], n.rect[2], n.rect[3])
}

// What of `before` is gone: one line per subtree, one for a run of siblings.
// Returns how many nodes went that did not show.
@(private = "file")
diff_gone :: proc(c: ^Compact, kept: []bool) -> (unseen: int) {
	flush :: proc(c: ^Compact, run: ^[dynamic]string, parent: int, kind: Kind, nodes: int, lines: ^int, more: ^int) {
		lines^ += 1 if len(run) > DIFF_FEW else len(run)
		if lines^ > DIFF_LINES {
			more^ += nodes
			c.whole = false
		} else if len(run) > DIFF_FEW {
			append(&c.out, fmt.tprintf("removed %d × %s from %s%s", len(run), KIND_NAMES[kind], c.before[parent].key, nodes_count(nodes, len(run))))
			c.whole = false
		} else {
			append(&c.out, ..run[:])
		}
		clear(run)
	}
	run := make([dynamic]string, context.temp_allocator)
	path := make([dynamic]int, context.temp_allocator) // the node of each depth above, and at, the current one
	total, lines, more := 0, 0, 0
	parent := -1
	kind: Kind
	for k := 0; k < len(kept); {
		n := c.before[k]
		resize(&path, n.depth + 1)
		path[n.depth] = k
		if kept[k] {
			k += 1
			continue
		}
		// What is under it went with it, but for what the app put elsewhere.
		count := 1
		for k += 1; k < len(kept) && !kept[k] && c.before[k].depth > n.depth; k += 1 {
			resize(&path, c.before[k].depth + 1)
			path[c.before[k].depth] = k
			count += 1
		}
		if .Hidden in n.states {
			unseen += count
			continue
		}
		if count > 1 do c.whole = false
		at := path[n.depth - 1] if n.depth > 0 else 0
		if at != parent || kind != n.kind {
			flush(c, &run, parent, kind, total, &lines, &more)
			total = 0
		}
		parent, kind = at, n.kind
		total += count
		append(&run, fmt.tprintf("removed %s%s", n.key, nodes_count(count)))
	}
	flush(c, &run, parent, kind, total, &lines, &more)
	if more > 0 do append(&c.out, fmt.tprintf("… %d more nodes removed", more))
	return
}

// ` (12 nodes)`, nothing for no more than `plain`.
@(private = "file")
nodes_count :: proc(n: int, plain := 1) -> string {
	return fmt.tprintf(" (%d nodes)", n) if n > plain else ""
}

// `s` quoted, a long one cut: `"The first words…" (1234 chars)`.
@(private = "file")
write_clipped :: proc(b: ^strings.Builder, s: string) {
	if len(s) <= DIFF_TEXT {
		fmt.sbprintf(b, "%q", s)
		return
	}
	fmt.sbprintf(b, "%q (%d chars)", strings.concatenate({s[:rune_floor(s, DIFF_TEXT * 3 / 4)], "…"}, context.temp_allocator), strings.rune_count(s))
}

// ` text "a" → "b"`. Of a long text only what differs, a little around it
// and the lengths; returns false then.
@(private = "file")
write_text_change :: proc(b: ^strings.Builder, old, new: string) -> (whole: bool) {
	if max(len(old), len(new)) <= DIFF_TEXT {
		fmt.sbprintf(b, " text %q → %q", old, new)
		return true
	}
	AROUND :: 12
	pre, suf := common_ends(old, new)
	part :: proc(b: ^strings.Builder, s: string, pre, suf: int) {
		from := rune_floor(s, max(pre - AROUND, 0))
		to := min(len(s) - suf + AROUND, len(s))
		if to - from > DIFF_TEXT do to = from + DIFF_TEXT
		to = rune_floor(s, to)
		fmt.sbprintf(b, "%q", strings.concatenate({"…" if from > 0 else "", s[from:to], "…" if to < len(s) else ""}, context.temp_allocator))
	}
	strings.write_string(b, " text ")
	part(b, old, pre, suf)
	strings.write_string(b, " → ")
	part(b, new, pre, suf)
	fmt.sbprintf(b, " (%d → %d chars)", strings.rune_count(old), strings.rune_count(new))
	return false
}

// The start of the character that byte `at` of `s` is in (all of `s` when
// past it).
@(private = "file")
rune_floor :: proc(s: string, at: int) -> int {
	at := at
	if at >= len(s) do return len(s)
	for at > 0 && !utf8.rune_start(s[at]) do at -= 1
	return at
}

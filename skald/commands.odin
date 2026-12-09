package skald

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"

// Commands: one text line in, one JSON line out. They arrive from listener
// clients (`APP send`, any socket client) and from playbooks (`APP play`).
// Reference: docs/DRIVING.md.

COMMANDS_HELP :: `commands (SEL is a CSS selector; quote it when it has spaces):
  help                    this list
  status                  frame, window size, pointer, node count
  outline [SEL]           the UI as indented text, or the subtrees of SEL's matches
  layout [SEL]            JSON: every node (or SEL's matches) with its box
  at X Y                  the node at a window point
  explain SEL             rules, declarations and box behind SEL's first match
  click X Y | click SEL   press and release there; replies with what changed
  hover SEL               move the pointer to the center of SEL's first match
  move X Y                move the pointer
  press [X Y]             press the button (moving there first)
  release [X Y]           release the button (moving there first)
  snap NAME [SEL]         NAME.png (window or SEL's first match) and NAME.layout.json
  assert SEL [TEXT]       fail unless SEL matches (and its first match shows TEXT)
  styles                  list the stylesheets
  style NAME PATH         add or replace stylesheet NAME from the file at PATH
  unstyle NAME            remove stylesheet NAME
  errors                  every stylesheet error
  viewport W H            resize the window
  stop                    make the app's wait return false
`

@(private)
MAX_LINE :: 16 * 1024 * 1024

// Origin of a command: a listener client's id, or PLAYBOOK_ORIGIN.
@(private)
PLAYBOOK_ORIGIN :: u64(0)

@(private)
Reply :: struct {
	ok:      bool,
	body:    string, // JSON fields, each starting with ','
	message: string, // the error, when not ok
}

// A command whose reply waits until the app has handled the events it caused.
@(private)
Pending :: struct {
	origin:  u64,
	outcome: string, // static string
	before:  []Snap_Node,
	arena:   ^mem.Dynamic_Arena,
}

@(private)
failure :: proc(format: string, args: ..any) -> Reply {
	return Reply{message = fmt.tprintf(format, ..args)}
}

// Runs one command line. `deferred` means the reply comes later from
// `finish_pending`, after the app has handled the events the command caused.
@(private)
execute :: proc(ui: ^UI, line: string, origin: u64) -> (reply: Reply, deferred: bool) {
	update(ui)
	trimmed := strings.trim_space(line)
	words, werr := split_words(trimmed)
	if werr != "" do return failure("%s", werr), false
	if len(words) == 0 do return failure("empty command"), false
	cmd, args := words[0], words[1:]
	rest := strings.trim_space(trimmed[len(cmd):]) // raw remainder, for selector commands
	b := strings.builder_make(context.temp_allocator)

	switch cmd {
	case "help":
		strings.write_string(&b, `,"help":`)
		write_json_string(&b, COMMANDS_HELP)

	case "status":
		fmt.sbprintf(&b, `,"frame":%d,"size":[%v,%v],"pointer":[%v,%v],"nodes":%d`, ui.frame, ui.size.x, ui.size.y, ui.pointer.x, ui.pointer.y, len(ui.nodes) - 1 - len(ui.free_list))

	case "outline":
		nodes, err := matches_or_all(ui, rest)
		if err != "" do return failure("%s", err), false
		fmt.sbprintf(&b, `,"frame":%d,"outline":`, ui.frame)
		write_json_string(&b, outline_text(ui, nodes))

	case "layout":
		nodes, err := matches_or_all(ui, rest)
		if err != "" do return failure("%s", err), false
		strings.write_byte(&b, ',')
		write_layout_fields(&b, ui, nodes)

	case "at":
		pos, ok := parse_point(args)
		if !ok || len(args) != 2 do return failure("usage: at X Y"), false
		hit := hit_test(ui, pos)
		if hit == 0 do return failure("no node at %v,%v (window is %vx%v)", pos.x, pos.y, ui.size.x, ui.size.y), false
		fmt.sbprintf(&b, `,"frame":%d,"key":`, ui.frame)
		write_json_string(&b, node_key(ui, hit))
		strings.write_string(&b, `,"node":`)
		write_json_string(&b, node_line(ui, hit))

	case "explain":
		node, err := first_match(ui, rest)
		if err != "" do return failure("%s", err), false
		fmt.sbprintf(&b, `,"frame":%d,"text":`, ui.frame)
		write_json_string(&b, explain(ui, node, context.temp_allocator))

	case "click":
		if pos, is_point := parse_point(args); is_point && len(args) == 2 {
			begin_pending(ui, origin, "clicked")
			pointer_down(ui, pos)
			pointer_up(ui, pos)
			return {}, true
		}
		if len(args) != 1 do return failure("usage: click X Y | click SEL"), false
		node, err := first_match(ui, args[0])
		if err != "" do return failure("%s", err), false
		p := begin_pending(ui, origin, "")
		p.outcome = CLICK_RESULT_NAMES[click(ui, node)]
		return {}, true

	case "hover":
		if len(args) != 1 do return failure("usage: hover SEL"), false
		node, err := first_match(ui, args[0])
		if err != "" do return failure("%s", err), false
		r := ui.nodes[node.index].rect
		begin_pending(ui, origin, "moved")
		pointer_move(ui, {r.x + r.w / 2, r.y + r.h / 2})
		return {}, true

	case "move", "press", "release":
		pos := ui.pointer
		if len(args) > 0 {
			p, ok := parse_point(args)
			if !ok || len(args) != 2 do return failure("usage: %s X Y", cmd), false
			pos = p
		} else if cmd == "move" {
			return failure("usage: move X Y"), false
		}
		switch cmd {
		case "move":
			begin_pending(ui, origin, "moved")
			pointer_move(ui, pos)
		case "press":
			begin_pending(ui, origin, "pressed")
			pointer_down(ui, pos)
		case "release":
			begin_pending(ui, origin, "released")
			pointer_up(ui, pos)
		}
		return {}, true

	case "snap":
		if len(args) < 1 || len(args) > 2 do return failure("usage: snap NAME [SEL]"), false
		node: Node
		if len(args) == 2 {
			n, err := first_match(ui, args[1])
			if err != "" do return failure("%s", err), false
			node = n
		}
		base := strings.trim_suffix(args[0], ".png")
		if !is_absolute(base) do base = strings.concatenate({out_dir(ui), "/", base}, context.temp_allocator)
		if dir := os.dir(base); dir != "" && dir != "." do os.make_directory_all(dir)
		data, ok := screenshot_png(ui, node, context.temp_allocator)
		if !ok do return failure("failed to encode PNG"), false
		image_path := strings.concatenate({base, ".png"}, context.temp_allocator)
		layout_path := strings.concatenate({base, ".layout.json"}, context.temp_allocator)
		if err := os.write_entire_file(image_path, data); err != nil do return failure("cannot write %s: %v", image_path, err), false
		layout := strings.builder_make(context.temp_allocator)
		strings.write_byte(&layout, '{')
		write_layout_fields(&layout, ui, nil)
		strings.write_string(&layout, "}\n")
		if err := os.write_entire_file(layout_path, strings.to_string(layout)); err != nil do return failure("cannot write %s: %v", layout_path, err), false
		w := int(data[16]) << 24 | int(data[17]) << 16 | int(data[18]) << 8 | int(data[19])
		h := int(data[20]) << 24 | int(data[21]) << 16 | int(data[22]) << 8 | int(data[23])
		fmt.sbprintf(&b, `,"frame":%d,"size":[%d,%d],"image":`, ui.frame, w, h)
		write_json_string(&b, absolute(image_path))
		strings.write_string(&b, `,"layout":`)
		write_json_string(&b, absolute(layout_path))
		ui.playbook.snaps += 1

	case "assert":
		if len(args) < 1 || len(args) > 2 do return failure("usage: assert SEL [TEXT]"), false
		node, err := first_match(ui, args[0])
		if err != "" do return failure("%s", err), false
		if len(args) == 2 {
			got := ui.nodes[node.index].text
			if got != args[1] do return failure("%s shows %q, expected %q", node_key(ui, node.index), got, args[1]), false
		}
		fmt.sbprintf(&b, `,"frame":%d,"node":`, ui.frame)
		write_json_string(&b, node_line(ui, node.index))

	case "styles":
		if len(args) != 0 do return failure("usage: styles"), false
		strings.write_string(&b, `,"sheets":[`)
		for s, k in ui.sheets {
			if k > 0 do strings.write_byte(&b, ',')
			strings.write_string(&b, `{"name":`)
			write_json_string(&b, s.name)
			fmt.sbprintf(&b, `,"errors":%d}`, len(s.errors))
		}
		strings.write_byte(&b, ']')

	case "style":
		if len(args) != 2 do return failure("usage: style NAME PATH"), false
		if args[0] == UA_SHEET_NAME do return failure("the built-in stylesheet cannot be replaced"), false
		data, err := os.read_entire_file(args[1], context.temp_allocator)
		if err != nil do return failure("cannot read %s: %v", args[1], err), false
		errs := add_stylesheet(ui, args[0], string(data))
		update(ui)
		fmt.sbprintf(&b, `,"frame":%d,"errors":`, ui.frame)
		write_errors(&b, errs)

	case "unstyle":
		if len(args) != 1 do return failure("usage: unstyle NAME"), false
		if args[0] == UA_SHEET_NAME do return failure("the built-in stylesheet cannot be removed"), false
		if !remove_stylesheet(ui, args[0]) do return failure("no stylesheet named '%s'", args[0]), false
		update(ui)
		fmt.sbprintf(&b, `,"frame":%d`, ui.frame)

	case "errors":
		strings.write_string(&b, `,"errors":`)
		write_errors(&b, style_errors(ui, context.temp_allocator))

	case "viewport":
		w, h: f64
		ok := len(args) == 2
		if ok do w, ok = strconv.parse_f64(args[0])
		if ok do h, ok = strconv.parse_f64(args[1])
		if !ok || w <= 0 || h <= 0 do return failure("usage: viewport W H (positive numbers)"), false
		set_window_size(ui, {f32(w), f32(h)})
		update(ui)
		fmt.sbprintf(&b, `,"frame":%d,"size":[%v,%v]`, ui.frame, ui.size.x, ui.size.y)

	case "stop":
		ui.quit = true

	case:
		return failure("unknown command '%s' (send 'help' for the list)", cmd), false
	}
	return Reply{ok = true, body = strings.to_string(b)}, false
}

// Splits a command line into words; double quotes group words and accept
// the escapes \" \\ \n \t.
@(private)
split_words :: proc(line: string) -> ([]string, string) {
	out := make([dynamic]string, context.temp_allocator)
	i := 0
	for i < len(line) {
		for i < len(line) && (line[i] == ' ' || line[i] == '\t') do i += 1
		if i >= len(line) do break
		if line[i] != '"' {
			start := i
			for i < len(line) && line[i] != ' ' && line[i] != '\t' do i += 1
			append(&out, line[start:i])
			continue
		}
		b := strings.builder_make(context.temp_allocator)
		i += 1
		closed := false
		for i < len(line) {
			ch := line[i]
			i += 1
			if ch == '"' {
				closed = true
				break
			}
			if ch == '\\' && i < len(line) {
				esc := line[i]
				i += 1
				switch esc {
				case 'n': strings.write_byte(&b, '\n')
				case 't': strings.write_byte(&b, '\t')
				case:     strings.write_byte(&b, esc)
				}
				continue
			}
			strings.write_byte(&b, ch)
		}
		if !closed do return nil, "unclosed quote"
		append(&out, strings.to_string(b))
	}
	return out[:], ""
}

@(private)
parse_point :: proc(args: []string) -> ([2]f32, bool) {
	if len(args) < 2 do return {}, false
	x, ok1 := strconv.parse_f64(args[0])
	y, ok2 := strconv.parse_f64(args[1])
	return {f32(x), f32(y)}, ok1 && ok2
}

@(private)
first_match :: proc(ui: ^UI, selector: string) -> (Node, string) {
	if selector == "" do return {}, "missing selector"
	nodes, err := select(ui, selector, 1, context.temp_allocator)
	if err != "" do return {}, err
	if len(nodes) == 0 do return {}, fmt.tprintf("no node matches '%s'", selector)
	return nodes[0], ""
}

// SEL's matches, or nil (meaning every node) for an empty selector.
@(private)
matches_or_all :: proc(ui: ^UI, selector: string) -> ([]Node, string) {
	if selector == "" do return nil, ""
	nodes, err := select(ui, selector, 0, context.temp_allocator)
	if err != "" do return nil, err
	if len(nodes) == 0 do return nil, fmt.tprintf("no node matches '%s'", selector)
	return nodes, ""
}

@(private)
out_dir :: proc(ui: ^UI) -> string {
	return ui.config.out_dir if ui.config.out_dir != "" else "snaps"
}

@(private)
is_absolute :: proc(path: string) -> bool {
	return strings.has_prefix(path, "/") || (len(path) > 2 && path[1] == ':')
}

@(private)
absolute :: proc(path: string) -> string {
	if is_absolute(path) do return path
	cwd, err := os.get_working_directory(context.temp_allocator)
	if err != nil do return path
	return strings.concatenate({cwd, "/", path}, context.temp_allocator)
}

@(private)
begin_pending :: proc(ui: ^UI, origin: u64, outcome: string) -> ^Pending {
	arena := new(mem.Dynamic_Arena, ui.allocator)
	mem.dynamic_arena_init(arena, ui.allocator, ui.allocator)
	p := Pending{origin = origin, outcome = outcome, arena = arena}
	p.before = take_snapshot(ui, mem.dynamic_arena_allocator(arena))
	append(&ui.pending, p)
	return &ui.pending[len(ui.pending) - 1]
}

@(private)
free_pending :: proc(ui: ^UI, p: ^Pending) {
	mem.dynamic_arena_destroy(p.arena)
	free(p.arena, ui.allocator)
}

// Replies to input commands once the app has handled their events.
@(private)
finish_pending :: proc(ui: ^UI) {
	if len(ui.pending) == 0 do return
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	after := take_snapshot(ui, context.temp_allocator)
	for &p in ui.pending {
		changes := diff_snapshots(p.before, after, context.temp_allocator)
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, `,"frame":%d,"outcome":`, ui.frame)
		write_json_string(&b, p.outcome)
		strings.write_string(&b, `,"changes":[`)
		for d, k in changes {
			if k > 0 do strings.write_byte(&b, ',')
			write_json_string(&b, d)
		}
		strings.write_byte(&b, ']')
		deliver(ui, p.origin, Reply{ok = true, body = strings.to_string(b)})
		free_pending(ui, &p)
	}
	clear(&ui.pending)
}

@(private)
deliver :: proc(ui: ^UI, origin: u64, reply: Reply) {
	if origin == PLAYBOOK_ORIGIN {
		playbook_reply(ui, reply)
	} else {
		send_line(ui, origin, format_reply(reply))
	}
}

@(private)
format_reply :: proc(reply: Reply) -> string {
	b := strings.builder_make(context.temp_allocator)
	if reply.ok {
		strings.write_string(&b, `{"status":"ok"`)
		strings.write_string(&b, reply.body)
		strings.write_byte(&b, '}')
	} else {
		strings.write_string(&b, `{"status":"error","message":`)
		write_json_string(&b, reply.message)
		strings.write_byte(&b, '}')
	}
	return strings.to_string(b)
}

// Every node, or `roots` and their subtrees, as indented text.
@(private)
outline_text :: proc(ui: ^UI, roots: []Node) -> string {
	if roots == nil do return snapshot_text(ui, context.temp_allocator)
	nodes := take_snapshot(ui, context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	wanted := make(map[string]struct{}, context.temp_allocator)
	for r in roots do wanted[node_key(ui, r.index)] = {}
	for k := 0; k < len(nodes); k += 1 {
		if nodes[k].key not_in wanted do continue
		base := nodes[k].depth
		for j := k; j < len(nodes) && (j == k || nodes[j].depth > base); j += 1 {
			for _ in 0 ..< nodes[j].depth - base do strings.write_string(&b, "  ")
			write_snap_line(&b, nodes[j])
			strings.write_byte(&b, '\n')
		}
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
		if n.kind == .Text || n.kind == .Button {
			strings.write_string(b, `,"text":`)
			write_json_string(b, n.text)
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

@(private)
write_json_string :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for i in 0 ..< len(s) {
		ch := s[i]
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

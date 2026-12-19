package skald

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:encoding/base64"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

// Commands: one text line in, one JSON line out. They come from a commands
// file or pipe (`APP run [FILE]`) or the control socket (`APP ctl`).
// Reference: docs/DRIVING.md.

COMMANDS_HELP :: `commands (SEL is a CSS selector; quote it when it has spaces):
  help                     this list
  tree [SEL]               the UI as indented text, or the subtrees of SEL's matches
  dump [SEL]               JSON: every node (or SEL's matches) with its box
  pick X Y                 the node at a window point
  explain SEL              rules, declarations and box behind SEL's first match
  click [FLAGS] X Y | click [FLAGS] SEL
                           press and release there; replies with what changed. FLAGS:
                           --button left|right|middle|back|forward, --mods ctrl+shift (any of
                           ctrl, shift, alt, super, primary), --clicks N (2: a double click)
  drag FROM TO             press at FROM, move to TO, release; FROM is SEL or X Y,
                           TO is SEL, X Y or --by DX DY
  drop SEL FILE...         drop files on SEL as dragged from a file manager (a Drop event)
  clipboard                the clipboard's text
  clipboard set TEXT       put TEXT on the clipboard
  hover SEL                move the pointer to the center of SEL's first match
  move X Y                 move the pointer
  down [X Y]               press the button (moving there first)
  up [X Y]                 release the button (moving there first)
  focus SEL                give SEL's first match keyboard focus (buttons, inputs)
  blur                     remove keyboard focus
  type TEXT                type TEXT into the focused input or textarea
  key KEY...               press keys in order: enter, tab, shift+tab, ctrl+a, primary+c, ...
  fill SEL TEXT            focus the input or textarea SEL and replace its value with TEXT, as typed
  choose SEL TEXT          choose the option TEXT of the dropdown, radio group or tabs SEL, or the item TEXT
                           of the open menu SEL, as a person would
  popover SEL X Y | popover SEL ANCHOR [below|above|start|end]
                           open the popover or menu SEL at a window point (a context menu)
                           or against the node ANCHOR, as the app's open_popover does
  slide SEL VALUE          move the slider SEL to VALUE (snapped to its step), as a person would
  wheel X Y DX DY          mouse wheel at X Y: scroll by DX DY px (positive = right, down)
  scroll SEL [ROW]         scroll SEL's first match into view; with ROW, show row ROW of the list SEL
  check [--target PX] [--contrast RATIO] [SEL]
                           usability problems (covered, small targets, cut-off text,
                           off-window, low contrast); fails when there are any
  screenshot NAME [SEL] [--labels]
                           write NAME.png (window or SEL's box) and NAME.json;
                           --labels tags each button and input with its key
  expect SEL [TEXT]        fail unless SEL matches (and its first match shows TEXT)
  record FILE              record input (window and commands) as a commands file
  record stop              stop recording; record alone tells whether it is on
  clock                    the UI clock (ms) and whether it is paused
  clock pause | run        stop the clock / let it follow real time again
  clock step MS            pause the clock and move it forward MS ms (caret blink, transitions, animations)
  clock settle             pause the clock and move it to the end of running transitions and finite animations
  css                      list the stylesheets
  css NAME PATH            add or replace stylesheet NAME from the file at PATH
  css NAME                 remove stylesheet NAME
  errors                   every stylesheet error
  size W H                 resize the window
  media                    what @media queries read: size, resolution, preferences
  media FEATURE VALUE      emulate a preference (prefers-color-scheme dark, ...; VALUE auto: the system's)
  matches QUERY            whether a media query list matches now
  perf                     time per stage of updates and window frames (wall clock: varies run to run), frame counters
  perf reset               start the times and counters over
  perf frames on [SCALE] | perf frames off
                           without a window: draw each changed frame's CPU side as a window would, at SCALE (1)
  quit                     make the app's wait return false
`

// Where a command came from; replies go back the same way. Control clients
// get ids from FIRST_CLIENT up.
@(private)
Origin :: distinct u64
@(private)
FROM_FILE :: Origin(0)
@(private)
FIRST_CLIENT :: Origin(1)
@(private)
FROM_BRIDGE :: max(Origin) // the web page's `skald.run` (web.odin)

// The most bytes `css NAME PATH` reads from a file.
@(private)
MAX_CSS_FILE :: 16 * 1024 * 1024

@(private)
Reply :: struct {
	ok:    bool,
	body:  string, // JSON fields, each starting with ','
	error: string,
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
failed :: proc(format: string, args: ..any) -> Reply {
	return Reply{error = fmt.tprintf(format, ..args)}
}

// Runs one command line. `deferred` means the reply comes later from
// `finish_pending`, after the app has handled the events the command caused.
@(private, optimization_mode = "favor_size")
execute :: proc(ui: ^UI, line: string, origin: Origin) -> (reply: Reply, deferred: bool) {
	update(ui)
	perf_present(ui) // what the commands before did, on screen before this one runs
	// Input commands that ran go into a recording as sent; the input they
	// cause is not recorded again.
	ui.in_command = true
	defer ui.in_command = false
	defer if ui.recording != nil && (deferred || reply.error == "") {
		if words, _ := split_words(strings.trim_space(line)); len(words) > 0 && (recorded_command(words[0]) || (words[0] == "clipboard" && len(words) > 1)) {
			record_line(ui, strings.trim_space(line))
			if words[0] == "size" do ui.recording.size = ui.size // not again when the window reports it
		}
	}
	trimmed := strings.trim_space(line)
	words, werr := split_words(trimmed)
	if werr != "" do return failed("%s", werr), false
	if len(words) == 0 do return failed("empty command"), false
	cmd, args := words[0], words[1:]
	rest := strings.trim_space(trimmed[first_word_end(trimmed):]) // raw remainder, for selector commands
	b := strings.builder_make(context.temp_allocator)

	switch cmd {
	case "help":
		strings.write_string(&b, `,"help":`)
		write_json_string(&b, COMMANDS_HELP)

	case "tree":
		nodes, err := matches_or_all(ui, rest)
		if err != "" do return failed("%s", err), false
		fmt.sbprintf(&b, `,"frame":%d,"tree":`, ui.frame)
		write_json_string(&b, tree_text(ui, nodes))

	case "dump":
		nodes, err := matches_or_all(ui, rest)
		if err != "" do return failed("%s", err), false
		strings.write_byte(&b, ',')
		write_layout_fields(&b, ui, nodes)

	case "pick":
		pos, ok := parse_point(args)
		if !ok || len(args) != 2 do return failed("usage: pick X Y"), false
		hit := hit_test(ui, pos)
		if hit == 0 do return failed("no node at %v,%v (window is %vx%v)", pos.x, pos.y, ui.size.x, ui.size.y), false
		fmt.sbprintf(&b, `,"frame":%d,"key":`, ui.frame)
		write_json_string(&b, node_key(ui, hit))
		strings.write_string(&b, `,"node":`)
		write_json_string(&b, node_line(ui, hit))
		strings.write_string(&b, `,"cursor":`)
		write_json_string(&b, CURSOR_NAMES[cursor_at(ui, pos)])
		if src, hot, has := cursor_image_at(ui, pos); has {
			strings.write_string(&b, `,"cursor_image":`)
			write_json_string(&b, src)
			fmt.sbprintf(&b, `,"cursor_hotspot":[%d,%d]`, hot.x, hot.y)
		}

	case "explain":
		node, err := first_match(ui, rest)
		if err != "" do return failed("%s", err), false
		fmt.sbprintf(&b, `,"frame":%d,"text":`, ui.frame)
		write_json_string(&b, explain(ui, node, context.temp_allocator))

	case "click":
		usage :: "usage: click [--button left|right|middle|back|forward] [--mods MODS] [--clicks N] (X Y | SEL)"
		button := Mouse_Button.Left
		mods: Mods
		clicks := 1
		rest_args := args
		for len(rest_args) >= 2 && strings.has_prefix(rest_args[0], "--") {
			switch rest_args[0] {
			case "--button":
				found := false
				for name, b in MOUSE_BUTTON_NAMES do if name == rest_args[1] {
					button, found = b, true
				}
				if !found do return failed("unknown button '%s' (left, right, middle, back, forward)", rest_args[1]), false
			case "--mods":
				m, ok := parse_mods(rest_args[1])
				if !ok do return failed("unknown modifiers '%s' (ctrl, shift, alt, super, primary, joined with +)", rest_args[1]), false
				mods = m
			case "--clicks":
				n, ok := strconv.parse_int(rest_args[1])
				if !ok || n < 1 || n > 3 do return failed("--clicks takes 1, 2 or 3"), false
				clicks = n
			case:
				return failed(usage), false
			}
			rest_args = rest_args[2:]
		}
		if pos, is_point := parse_point(rest_args); is_point && len(rest_args) == 2 {
			begin_pending(ui, origin, "clicked")
			click_at(ui, pos, button, mods, clicks)
			return {}, true
		}
		if len(rest_args) != 1 do return failed(usage), false
		node, err := first_match(ui, rest_args[0])
		if err != "" do return failed("%s", err), false
		p := begin_pending(ui, origin, "")
		p.result = CLICK_RESULT_NAMES[click(ui, node, button, mods, clicks)]
		return {}, true

	case "drag":
		usage :: "usage: drag FROM TO (FROM: SEL or X Y; TO: SEL, X Y or --by DX DY)"
		from, to: [2]f32
		rest_args := args
		from_node: Node
		if pos, is_point := parse_point(rest_args); is_point {
			from, rest_args = pos, rest_args[2:]
		} else if len(rest_args) >= 1 {
			node, err := first_match(ui, rest_args[0])
			if err != "" do return failed("%s", err), false
			from_node, rest_args = node, rest_args[1:]
		}
		if len(rest_args) == 0 do return failed(usage), false
		if from_node != {} {
			at, res := click_point(ui, from_node)
			if res != .Clicked {
				p := begin_pending(ui, origin, "")
				p.result = CLICK_RESULT_NAMES[res]
				return {}, true
			}
			from = at
		}
		switch {
		case rest_args[0] == "--by":
			d, ok := parse_point(rest_args[1:])
			if !ok || len(rest_args) != 3 do return failed(usage), false
			to = from + d
		case len(rest_args) == 2:
			pos, ok := parse_point(rest_args)
			if !ok do return failed(usage), false
			to = pos
		case len(rest_args) == 1:
			node, err := first_match(ui, rest_args[0])
			if err != "" do return failed("%s", err), false
			i := node.index
			if r := ui.nodes[i].rect; r.w <= 0 || r.h <= 0 || hidden(ui, i) do return failed("%s has no visible box to drag to", node_key(ui, i)), false
			at, shown := aim_point(ui, i)
			if !shown do return failed("%s is outside the window", node_key(ui, i)), false
			to = at
		case:
			return failed(usage), false
		}
		begin_pending(ui, origin, "dragged")
		drag(ui, from, to)
		return {}, true

	case "drop":
		if len(args) < 2 do return failed("usage: drop SEL FILE..."), false
		node, err := first_match(ui, args[0])
		if err != "" do return failed("%s", err), false
		at, res := click_point(ui, node)
		p := begin_pending(ui, origin, "")
		p.result = CLICK_RESULT_NAMES[res] if res != .Clicked else "dropped"
		if res != .Clicked do return {}, true
		files := make([]Dropped_File, len(args) - 1, context.temp_allocator)
		for path, k in args[1:] {
			// As a file manager gives it: the whole path (a browser has the
			// name alone, and no contents to give here).
			name := absolute(path) if HAS_FILES else path
			_, size, regular := sys_stat(name)
			files[k] = {name = name, size = int(size) if regular else (-1 if HAS_FILES else 0)}
		}
		pointer_drop(ui, at, files)
		return {}, true

	case "clipboard":
		switch {
		case len(args) == 0:
		case len(args) == 2 && args[0] == "set":
			clipboard_set(ui, args[1])
		case:
			return failed(`usage: clipboard | clipboard set TEXT (quote text with spaces)`), false
		}
		strings.write_string(&b, `,"clipboard":`)
		write_json_string(&b, clipboard_get(ui))

	case "hover":
		if len(args) != 1 do return failed("usage: hover SEL"), false
		node, err := first_match(ui, args[0])
		if err != "" do return failed("%s", err), false
		// As `click` finds its point: a node scrolled out of view is scrolled
		// in, and one with no visible box (hidden, outside the window or its
		// scroll container) is not hovered at all.
		i := node.index
		p := begin_pending(ui, origin, "")
		p.result = "hidden"
		if r := ui.nodes[i].rect; r.w > 0 && r.h > 0 && !hidden(ui, i) {
			scroll_into_view(ui, i)
			if !valid(ui, node) do return {}, true // its update removed it: still "hidden"
			if at, shown := aim_point(ui, i); shown {
				p.result = "moved"
				pointer_move(ui, at)
			}
		}
		return {}, true

	case "move", "down", "up":
		pos := ui.pointer
		if len(args) > 0 {
			p, ok := parse_point(args)
			if !ok || len(args) != 2 do return failed("usage: %s X Y", cmd), false
			pos = p
		} else if cmd == "move" {
			return failed("usage: move X Y"), false
		}
		switch cmd {
		case "move":
			begin_pending(ui, origin, "moved")
			pointer_move(ui, pos)
		case "down":
			begin_pending(ui, origin, "pressed")
			pointer_down(ui, pos)
		case "up":
			begin_pending(ui, origin, "released")
			// The pointer goes there first, as a window's would: a drag (of a
			// slider, a scrollbar, a text selection) takes its last position
			// from that move, then the release ends it.
			pointer_move(ui, pos)
			pointer_up(ui, pos)
		}
		return {}, true

	case "focus":
		if len(args) != 1 do return failed("usage: focus SEL"), false
		node, err := first_match(ui, args[0])
		if err != "" do return failed("%s", err), false
		if !focusable(ui, node.index) do return failed("%s cannot take focus (only enabled, visible buttons, clickable boxes and inputs can)", node_key(ui, node.index)), false
		begin_pending(ui, origin, "focused")
		focus(ui, node)
		return {}, true

	case "blur":
		if len(args) != 0 do return failed("usage: blur"), false
		begin_pending(ui, origin, "blurred")
		blur(ui)
		return {}, true

	case "type":
		if len(args) != 1 do return failed(`usage: type TEXT (quote text with spaces: type "hello world")`), false
		if focused_input(ui) == 0 do return failed("no input or textarea has focus (use 'focus SEL', 'click SEL' or 'fill SEL TEXT')"), false
		if !is_editable(ui, focused_input(ui)) do return failed("%s is read-only", node_key(ui, focused_input(ui))), false
		begin_pending(ui, origin, "typed")
		text_input(ui, args[0])
		return {}, true

	case "key":
		if len(args) == 0 do return failed("usage: key KEY... (e.g. key enter, key ctrl+a backspace)"), false
		keys := make([]Key_Press, len(args), context.temp_allocator)
		for a, k in args {
			key, mods, ok := parse_key(a)
			if !ok do return failed("unknown key '%s' (names: a-z, 0-9, enter, tab, escape, backspace, delete, space, left, right, up, down, home, end, pageup, pagedown, f1-f12, minus, ...; modifiers: ctrl, shift, alt, super, primary)", a), false
			keys[k] = {key, mods}
		}
		p := begin_pending(ui, origin, "pressed")
		p.keys = make([]Key_Press, len(keys), mem.dynamic_arena_allocator(p.arena))
		copy(p.keys, keys)
		press_pending_keys(ui, p)
		return {}, true

	case "fill":
		if len(args) != 2 do return failed(`usage: fill SEL TEXT (quote text with spaces)`), false
		node, err := first_match(ui, args[0])
		if err != "" do return failed("%s", err), false
		if !is_field(ui.nodes[node.index].kind) do return failed("%s is a %s, not an input or textarea", node_key(ui, node.index), KIND_NAMES[ui.nodes[node.index].kind]), false
		if !focusable(ui, node.index) do return failed("%s cannot take focus (disabled or hidden)", node_key(ui, node.index)), false
		if !is_editable(ui, node.index) do return failed("%s is read-only", node_key(ui, node.index)), false
		begin_pending(ui, origin, "filled")
		focus(ui, node)
		i := node.index
		ui.nodes[i].anchor = 0
		ui.nodes[i].caret = i32(len(ui.nodes[i].text))
		if text := field_value(ui, i, args[1]); text != "" {
			replace_selection(ui, i, text, .Other)
		} else if ui.nodes[i].text != "" {
			replace_selection(ui, i, "", .Other)
		}
		return {}, true

	case "choose":
		if len(args) != 2 do return failed(`usage: choose SEL TEXT (quote text with spaces)`), false
		node, err := first_match(ui, args[0])
		if err != "" do return failed("%s", err), false
		i := node.index
		kind := ui.nodes[i].kind
		if kind == .Menu {
			if .Open not_in ui.nodes[i].flags do return failed("%s is not open (open it as the app does, or with 'popover %s X Y')", node_key(ui, i), node_key(ui, i)), false
			item, ierr := menu_item_named(ui, i, args[1])
			if ierr != "" do return failed("%s", ierr), false
			if !focusable(ui, item) do return failed("%s cannot be used (disabled or hidden)", node_key(ui, item)), false
			begin_pending(ui, origin, "chosen")
			set_focus(ui, item, true)
			menu_key(ui, item, .Enter, {}) // its action, or its submenu
			return {}, true
		}
		if kind != .Dropdown && !is_choice_group(kind) do return failed("%s is a %s, not a dropdown, radio group, tabs or menu", node_key(ui, i), KIND_NAMES[kind]), false
		k, oerr := option_index(ui, i, args[1])
		if oerr != "" do return failed("%s", oerr), false
		// A dropdown is used itself; a group through the item for TEXT.
		target := i if kind == .Dropdown else choice_item(ui, i, k)
		if target == 0 do return failed("%s has no item for %q", node_key(ui, i), args[1]), false
		if !focusable(ui, target) do return failed("%s cannot be used (disabled or hidden)", node_key(ui, target)), false
		begin_pending(ui, origin, "chosen")
		focus(ui, handle(ui, target))
		if kind == .Dropdown {
			choose_option(ui, i, k)
		} else {
			choose_choice(ui, i, k)
		}
		return {}, true

	case "popover":
		usage :: "usage: popover SEL X Y | popover SEL ANCHOR [below|above|start|end]"
		if len(args) != 2 && len(args) != 3 do return failed(usage), false
		node, err := first_match(ui, args[0])
		if err != "" do return failed("%s", err), false
		i := node.index
		if !is_popover(ui.nodes[i].kind) do return failed("%s is a %s, not a popover or menu", node_key(ui, i), KIND_NAMES[ui.nodes[i].kind]), false
		if pos, is_point := parse_point(args[1:]); is_point && len(args) == 3 {
			begin_pending(ui, origin, "opened")
			open_popover_at(ui, node, pos)
			return {}, true
		}
		anchor, aerr := first_match(ui, args[1])
		if aerr != "" do return failed("%s", aerr), false
		if is_ancestor_or_self(ui, i, anchor.index) do return failed("%s is inside %s: a popover is placed against a node outside it", node_key(ui, anchor.index), node_key(ui, i)), false
		side := Popover_Side.Below
		if len(args) == 3 {
			switch args[2] {
			case "below": side = .Below
			case "above": side = .Above
			case "start": side = .Start
			case "end":   side = .End
			case:         return failed("popover: unknown side %q (below, above, start, end); %s", args[2], usage), false
			}
		}
		begin_pending(ui, origin, "opened")
		open_popover(ui, node, anchor, side)
		return {}, true

	case "slide":
		if len(args) != 2 do return failed("usage: slide SEL VALUE"), false
		node, err := first_match(ui, args[0])
		if err != "" do return failed("%s", err), false
		i := node.index
		if ui.nodes[i].kind != .Slider do return failed("%s is a %s, not a slider", node_key(ui, i), KIND_NAMES[ui.nodes[i].kind]), false
		if !focusable(ui, i) do return failed("%s cannot be used (disabled or hidden)", node_key(ui, i)), false
		v, ok := parse_finite(args[1])
		if !ok do return failed("slide: %q is not a number", args[1]), false
		lo, hi := node_ext(ui, i).range[0], node_ext(ui, i).range[1]
		if v < lo || v > hi do return failed("%s goes from %v to %v; %v is outside", node_key(ui, i), lo, hi, v), false
		begin_pending(ui, origin, "slid")
		focus(ui, node)
		slide_to(ui, i, v)
		return {}, true

	case "wheel":
		vals: [4]f32
		ok := len(args) == 4
		for k in 0 ..< 4 {
			if !ok do break
			v: f32
			v, ok = parse_finite_f32(args[k])
			vals[k] = v
		}
		if !ok do return failed("usage: wheel X Y DX DY (DY > 0 scrolls down)"), false
		p := begin_pending(ui, origin, "")
		p.result = "scrolled" if pointer_wheel(ui, {vals[0], vals[1]}, {vals[2], vals[3]}) else "nothing to scroll"
		return {}, true

	case "scroll":
		if len(args) != 1 && len(args) != 2 do return failed("usage: scroll SEL [ROW]"), false
		node, err := first_match(ui, args[0])
		if err != "" do return failed("%s", err), false
		if len(args) == 2 {
			if ui.nodes[node.index].kind != .List do return failed("%s is a %s, not a list (ROW is for lists)", node_key(ui, node.index), KIND_NAMES[ui.nodes[node.index].kind]), false
			row, ok := strconv.parse_int(args[1])
			count := ui.lists[node.index].count
			if !ok || row < 0 || row >= count do return failed("%s has rows 0 to %d; %q is not one", node_key(ui, node.index), count - 1, args[1]), false
			p := begin_pending(ui, origin, "")
			p.result = "scrolled" if scroll_to_row(ui, node, row) else "already in view"
			return {}, true
		}
		p := begin_pending(ui, origin, "")
		p.result = "scrolled" if scroll_into_view(ui, node.index, programmatic = true) else "already in view"
		return {}, true

	case "check":
		opts: Check_Options
		rest_args := args
		for len(rest_args) >= 2 && (rest_args[0] == "--target" || rest_args[0] == "--contrast") {
			v, ok := parse_finite_f32(rest_args[1])
			if !ok || v <= 0 do return failed("usage: check [--target PX] [--contrast RATIO] [SEL]"), false
			if rest_args[0] == "--target" do opts.min_target = v
			else do opts.min_contrast = v
			rest_args = rest_args[2:]
		}
		roots, err := matches_or_all(ui, strings.join(rest_args, " ", context.temp_allocator))
		if err != "" do return failed("%s", err), false
		issues := make([dynamic]Issue, context.temp_allocator)
		if roots == nil {
			append(&issues, ..check_usability(ui, {}, opts, context.temp_allocator))
		} else {
			for n in roots do append(&issues, ..check_usability(ui, n, opts, context.temp_allocator))
		}
		if len(issues) > 0 {
			eb := strings.builder_make(context.temp_allocator)
			fmt.sbprintf(&eb, "%d usability problem%s:", len(issues), "" if len(issues) == 1 else "s")
			for it in issues do fmt.sbprintf(&eb, "\n  %s: %s", ISSUE_NAMES[it.kind], it.message)
			return failed("%s", strings.to_string(eb)), false
		}
		fmt.sbprintf(&b, `,"frame":%d,"issues":[]`, ui.frame)

	case "screenshot":
		labels := false
		words := make([dynamic]string, context.temp_allocator)
		for a in args {
			if a == "--labels" do labels = true
			else do append(&words, a)
		}
		if len(words) < 1 || len(words) > 2 do return failed("usage: screenshot NAME [SEL] [--labels]"), false
		node: Node
		if len(words) == 2 {
			n, err := first_match(ui, words[1])
			if err != "" do return failed("%s", err), false
			node = n
			if r := ui.nodes[n.index].rect; r.w < 1 || r.h < 1 || hidden(ui, n.index) do return failed("%s has no visible box to capture", words[1]), false
		}
		data, ok := screenshot_png(ui, node, context.temp_allocator, labels)
		if !ok do return failed("failed to render or encode the PNG (%vx%v px)", ui.size.x, ui.size.y), false
		w := int(data[16]) << 24 | int(data[17]) << 16 | int(data[18]) << 8 | int(data[19])
		h := int(data[20]) << 24 | int(data[21]) << 16 | int(data[22]) << 8 | int(data[23])
		fmt.sbprintf(&b, `,"frame":%d,"size":[%d,%d],"png":`, ui.frame, w, h)
		if !HAS_FILES {
			// The browser: the picture itself, as a data URL.
			url := strings.concatenate({"data:image/png;base64,", base64.encode(data, allocator = context.temp_allocator)}, context.temp_allocator)
			write_json_string(&b, url)
			ui.run.screenshots += 1
			break
		}
		base := strings.trim_suffix(words[0], ".png")
		if !is_absolute(base) do base = strings.concatenate({out_dir(ui), "/", base}, context.temp_allocator)
		sys_make_dirs(sys_dir(base))
		png_path := strings.concatenate({base, ".png"}, context.temp_allocator)
		json_path := strings.concatenate({base, ".json"}, context.temp_allocator)
		if err := sys_write_file(png_path, data); err != "" do return failed("%s", err), false
		layout := strings.builder_make(context.temp_allocator)
		strings.write_byte(&layout, '{')
		write_layout_fields(&layout, ui, nil)
		strings.write_string(&layout, "}\n")
		if err := sys_write_file(json_path, transmute([]byte)strings.to_string(layout)); err != "" do return failed("%s", err), false
		write_json_string(&b, absolute(png_path))
		strings.write_string(&b, `,"layout":`)
		write_json_string(&b, absolute(json_path))
		ui.run.screenshots += 1

	case "expect":
		if len(args) < 1 || len(args) > 2 do return failed("usage: expect SEL [TEXT]"), false
		node, err := first_match(ui, args[0])
		if err != "" do return failed("%s", err), false
		if len(args) == 2 {
			got := ui.nodes[node.index].text
			if field_opts(ui, node.index).password do got = masked(ui, got) // what it shows
			if got != args[1] do return failed("%s shows %q, expected %q", node_key(ui, node.index), got, args[1]), false
		}
		fmt.sbprintf(&b, `,"frame":%d,"node":`, ui.frame)
		write_json_string(&b, node_line(ui, node.index))

	case "css":
		switch len(args) {
		case 0:
			strings.write_string(&b, `,"sheets":[`)
			for s, k in ui.sheets {
				if k > 0 do strings.write_byte(&b, ',')
				strings.write_string(&b, `{"name":`)
				write_json_string(&b, s.name)
				fmt.sbprintf(&b, `,"errors":%d}`, len(s.errors))
			}
			strings.write_byte(&b, ']')
		case 1:
			if args[0] == UA_SHEET_NAME do return failed("the built-in stylesheet cannot be removed"), false
			if !remove_stylesheet(ui, args[0]) do return failed("no stylesheet named '%s'", args[0]), false
			update(ui)
			fmt.sbprintf(&b, `,"frame":%d`, ui.frame)
		case 2:
			if args[0] == UA_SHEET_NAME do return failed("the built-in stylesheet cannot be replaced"), false
			if HAS_FILES {
				// A stylesheet is a regular file of a sane size: a device or a
				// pipe (`/dev/zero`) would never end, a huge file fill memory.
				_, size, regular := sys_stat(args[1])
				if !regular do return failed("cannot read %s: not a regular file", args[1]), false
				if size > MAX_CSS_FILE do return failed("cannot read %s: %d bytes, more than the %d a stylesheet may have", args[1], size, MAX_CSS_FILE), false
			}
			data, err := sys_read_file(args[1], context.temp_allocator)
			if err != "" do return failed("%s", err), false
			errs := add_stylesheet_source(ui, args[0], string(data))
			update(ui)
			fmt.sbprintf(&b, `,"frame":%d,"errors":`, ui.frame)
			write_errors(&b, errs)
		case:
			return failed("usage: css [NAME [PATH]]"), false
		}

	case "errors":
		strings.write_string(&b, `,"errors":`)
		write_errors(&b, style_errors(ui, context.temp_allocator))

	case "record":
		switch {
		case len(args) == 1 && args[0] == "stop":
			if ui.recording == nil do return failed("not recording"), false
			path, n, write_err := stop_recording(ui)
			if write_err != "" do return failed("recording to %s is incomplete (%d commands written): %s", path, n, write_err), false
			strings.write_string(&b, `,"recording":`)
			write_json_string(&b, path)
			fmt.sbprintf(&b, `,"active":false,"commands":%d`, n)
		case len(args) == 1:
			if err := start_recording(ui, args[0]); err != "" do return failed("%s", err), false
			strings.write_string(&b, `,"recording":`)
			write_json_string(&b, ui.recording.path)
			fmt.sbprintf(&b, `,"active":true,"commands":%d`, ui.recording.commands)
		case len(args) == 0:
			if ui.recording == nil do return failed("not recording"), false
			if ui.recording.err != "" do return failed("recording to %s has failed (%d commands written): %s; `record stop` ends it", ui.recording.path, ui.recording.commands, ui.recording.err), false
			strings.write_string(&b, `,"recording":`)
			write_json_string(&b, ui.recording.path)
			fmt.sbprintf(&b, `,"active":true,"commands":%d`, ui.recording.commands)
		case:
			return failed("usage: record FILE | record stop | record"), false
		}

	case "clock":
		switch {
		case len(args) == 0:
		case len(args) == 1 && args[0] == "pause":
			pause_clock(ui)
		case len(args) == 1 && args[0] == "run":
			run_clock(ui)
		case len(args) == 2 && args[0] == "step":
			ms, ok := strconv.parse_i64(args[1])
			if !ok || ms < 0 do return failed("usage: clock step MS (MS >= 0)"), false
			step_clock(ui, ms)
		case len(args) == 1 && args[0] == "settle":
			settle_clock(ui)
		case:
			return failed("usage: clock | clock pause | clock run | clock step MS | clock settle"), false
		}
		update(ui)
		moving := 0
		for &a in ui.animations do if !a.settled do moving += 1
		fmt.sbprintf(&b, `,"clock":%d,"paused":%v,"transitions":%d,"animations":%d`, clock_ms(ui), ui.clock.paused, len(ui.transitions), moving)

	case "size":
		w, h: f32
		ok := len(args) == 2
		if ok do w, ok = parse_finite_f32(args[0])
		if ok do h, ok = parse_finite_f32(args[1])
		if !ok || w <= 0 || h <= 0 do return failed("usage: size W H (positive numbers)"), false
		if w > MAX_WINDOW_SIDE || h > MAX_WINDOW_SIDE do return failed("at most %d px a side", MAX_WINDOW_SIDE), false
		if window_is_open(ui) {
			window_resize(ui, {w, h}) // the window manager may pick another size
		} else {
			set_window_size(ui, {w, h})
		}
		update(ui)
		fmt.sbprintf(&b, `,"frame":%d,"size":[%v,%v]`, ui.frame, ui.size.x, ui.size.y)

	case "media":
		switch len(args) {
		case 0:
		case 2:
			if err := emulate_media(ui, args[0], args[1]); err != "" do return failed("%s", err), false
			update(ui)
		case:
			return failed("usage: media | media FEATURE VALUE"), false
		}
		env := media_env(ui)
		fmt.sbprintf(&b, `,"frame":%d,"width":%v,"height":%v,"resolution":%v`, ui.frame, env.size.x, env.size.y, env.scale)
		for f in MEDIA_FEATURES do if f.type == .Discrete {
			_, value := feature_now(f.name, &env)
			fmt.sbprintf(&b, `,"%s":"%s"`, f.name, value)
		}
		strings.write_string(&b, `,"emulated":[`)
		k := 0
		for p in ui.media_overridden {
			if k > 0 do strings.write_byte(&b, ',')
			fmt.sbprintf(&b, `"%s"`, MEDIA_PREF_FEATURES[p])
			k += 1
		}
		strings.write_byte(&b, ']')

	case "matches":
		if rest == "" do return failed("usage: matches QUERY"), false
		yes, err := media_matches(ui, rest)
		if err != "" do return failed("%s", err), false
		fmt.sbprintf(&b, `,"matches":%v`, yes)

	case "perf":
		switch {
		case len(args) == 0:
			write_perf(&b, ui)
		case len(args) == 1 && args[0] == "reset":
			perf_reset(ui)
			fmt.sbprintf(&b, `,"frame":%d`, ui.frame)
		case len(args) >= 2 && len(args) <= 3 && args[0] == "frames" && args[1] == "on":
			scale := 1.0
			if len(args) == 3 {
				ok: bool
				scale, ok = strconv.parse_f64(args[2])
				if !ok || !(scale > 0 && scale <= 8) do return failed("usage: perf frames on [SCALE] (0 < SCALE <= 8)"), false
			}
			if window_is_open(ui) do return failed("perf frames: the app has a window, whose frames are timed already"), false
			perf_frames_on(ui, f32(scale))
			fmt.sbprintf(&b, `,"frame":%d`, ui.frame)
		case len(args) == 2 && args[0] == "frames" && args[1] == "off":
			perf_frames_off(ui)
			fmt.sbprintf(&b, `,"frame":%d`, ui.frame)
		case:
			return failed("usage: perf | perf reset | perf frames on [SCALE] | perf frames off"), false
		}

	case "quit":
		ui.quit = true

	case:
		return failed("unknown command '%s' (send 'help' for the list)", cmd), false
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

// `s` as a number: strconv.parse_f64 also takes "NaN" and "Inf", which no
// argument can be (and a reply with one is not valid JSON).
@(private)
parse_finite :: proc(s: string) -> (v: f64, ok: bool) {
	v, ok = strconv.parse_f64(s)
	return v, ok && !math.is_nan(v) && !math.is_inf(v)
}

// `parse_finite`, and within what an f32 holds.
@(private)
parse_finite_f32 :: proc(s: string) -> (v: f32, ok: bool) {
	d, parsed := parse_finite(s)
	v = f32(d)
	return v, parsed && !math.is_inf(v)
}

@(private)
parse_point :: proc(args: []string) -> ([2]f32, bool) {
	if len(args) < 2 do return {}, false
	x, ok1 := parse_finite_f32(args[0])
	y, ok2 := parse_finite_f32(args[1])
	return {x, y}, ok1 && ok2
}

// Where the first word of `line` (no leading space) ends: a word in double
// quotes (`"tree" #a`) ends after its closing quote, as `split_words` reads it.
@(private)
first_word_end :: proc(line: string) -> int {
	i := 0
	if len(line) > 0 && line[0] == '"' {
		for i = 1; i < len(line); i += 1 {
			switch line[i] {
			case '\\': i += 1
			case '"':  return i + 1
			}
		}
		return len(line)
	}
	for i < len(line) && line[i] != ' ' && line[i] != '\t' do i += 1
	return i
}

// The first node SEL matches. SEL is a CSS selector or a node key as `tree`,
// diffs and labeled screenshots show it (`#list/row[2]`, `window`).
@(private)
first_match :: proc(ui: ^UI, selector: string) -> (Node, string) {
	if selector == "" do return {}, "missing selector"
	if is_key_path(selector) {
		i, err := resolve_key(ui, selector)
		if err != "" do return {}, err
		return handle(ui, i), ""
	}
	nodes, err := select(ui, selector, 1, context.temp_allocator)
	if err != "" do return {}, err
	if len(nodes) == 0 do return {}, fmt.tprintf("no node matches '%s'", selector)
	return nodes[0], ""
}

// SEL's matches, or nil (meaning every node) for an empty selector.
@(private)
matches_or_all :: proc(ui: ^UI, selector: string) -> ([]Node, string) {
	if selector == "" do return nil, ""
	if is_key_path(selector) {
		n, err := first_match(ui, selector)
		if err != "" do return nil, err
		out := make([]Node, 1, context.temp_allocator)
		out[0] = n
		return out, ""
	}
	nodes, err := select(ui, selector, 0, context.temp_allocator)
	if err != "" do return nil, err
	if len(nodes) == 0 do return nil, fmt.tprintf("no node matches '%s'", selector)
	return nodes, ""
}

@(private)
out_dir :: proc(ui: ^UI) -> string {
	return ui.config.out_dir if ui.config.out_dir != "" else "screenshots"
}

// Whether `path` names a place without reference to the working directory.
// (A drive and colon mean a drive only on Windows: "a:b" is a file name on
// the others, and `C:foo` there is relative to the drive's own directory.)
@(private)
is_absolute :: proc(path: string) -> bool {
	if strings.has_prefix(path, "/") do return true
	when ODIN_OS == .Windows {
		if strings.has_prefix(path, `\`) do return true // \rooted, \\server\share
		if len(path) >= 3 && path[1] == ':' && (path[2] == '\\' || path[2] == '/') {
			c := path[0] | 0x20
			return c >= 'a' && c <= 'z'
		}
	}
	return false
}

@(private)
absolute :: proc(path: string) -> string {
	if is_absolute(path) do return path
	cwd := sys_cwd()
	if cwd == "" do return path
	return strings.concatenate({cwd, "/", path}, context.temp_allocator)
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
		diff := diff_snapshots(p.before, after, context.temp_allocator)
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, `,"frame":%d,"result":`, ui.frame)
		write_json_string(&b, p.result)
		strings.write_string(&b, `,"diff":[`)
		for d, k in diff {
			if k > 0 do strings.write_byte(&b, ',')
			write_json_string(&b, d)
		}
		strings.write_byte(&b, ']')
		deliver(ui, p.origin, Reply{ok = true, body = strings.to_string(b)})
		free_pending(ui, &p)
		done += 1
	}
	return false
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

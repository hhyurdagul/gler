package gler

import "core:fmt"
import "core:mem"
import "core:encoding/base64"
import "core:strconv"
import "core:strings"

// Commands: one text line in, one JSON line out. They come from a commands
// file or pipe (`APP run [FILE]`) or the control socket (`APP ctl`).
// Reference: docs/DRIVING.md.

COMMANDS_HELP :: `commands (SEL is a CSS selector, a key as tree shows it, or a selector ending in what the
node shows or is: "button:text(Save as)", ":contains(error)", ":role(tab):text(Files)"; quote it
when it has spaces):
  help                     this list
  tree [--controls] [--depth N] [SEL]
                           the UI as indented text, or the subtrees of SEL's matches; --depth N: N levels
                           of them; --controls: only what can be operated now, a short line each
  diff                     every change the last reply told of, one a line: replies name what changed or
                           appeared, and count what only moved, what a long list or a hidden page holds, ...
  dump [SEL]               JSON: every node (or SEL's matches) with its box
  pick X Y                 the node at a window point
  explain [--json] SEL     rules, declarations and box behind SEL's first match (--json: as an object)
  click [FLAGS] X Y | click [FLAGS] SEL
                           press and release there; replies with what changed. FLAGS:
                           --button left|right|middle|back|forward, --mods ctrl+shift (any of
                           ctrl, shift, alt, super, primary), --clicks N (2: a double click)
  drag FROM TO             press at FROM, move to TO, release; FROM is SEL or X Y,
                           TO is SEL, X Y or --by DX DY
  drop SEL FILE... | drop X Y FILE...
                           drop files on SEL (or at a point) as dragged from a file manager (a Drop event)
  drop SEL --text TEXT | drop X Y --text TEXT
                           drop TEXT as dragged from another app: an editable input, textarea
                           or para takes it where it falls, anything else gets a Drop event
  files [PATH... | --cancel]
                           answer the file dialog the app opened (no system dialog shows without a window,
                           or when a command made the app ask); alone: which it is
  clipboard                the clipboard's text
  clipboard set TEXT       put TEXT on the clipboard
  clipboard html HTML TEXT put TEXT on it with its formatting, as a browser does (without a window)
  clipboard image PATH     put the image file at PATH (or the app's image of that name) on the clipboard
  hover SEL                move the pointer to the center of SEL's first match
  move X Y                 move the pointer
  down [X Y]               press the button (moving there first)
  up [X Y]                 release the button (moving there first)
  focus SEL                give SEL's first match keyboard focus (buttons, inputs)
  blur                     remove keyboard focus
  type TEXT                type TEXT into the focused input, textarea or editable para
  key KEY...               press keys in order: enter, tab, shift+tab, ctrl+a, primary+c, ...
  fill SEL TEXT            focus the input, textarea or editable para SEL and replace its value with TEXT, as typed
  choose SEL TEXT          choose the option TEXT of the dropdown, radio group or tabs SEL, or the item TEXT
                           of the open menu SEL, as a person would
  popover SEL X Y | popover SEL ANCHOR [below|above|start|end]
                           open the popover or menu SEL at a window point (a context menu)
                           or against the node ANCHOR, as the app's open_popover does
  slide SEL VALUE          move the slider SEL to VALUE (snapped to its step), as a person would
  wheel X Y DX DY          mouse wheel at X Y: scroll by DX DY px (positive = right, down)
  zoom SEL FACTOR          pinch over the middle of SEL (or X Y FACTOR: over a point): 2 is twice as large
  scroll SEL [ROW]         scroll SEL's first match into view; with ROW, show row ROW of the list SEL
  select SEL [FROM TO]     select characters FROM to TO of the input, textarea or selectable text SEL
                           (all of it without a range); an input is focused
  select SEL FROM SEL2 TO  select from character FROM of the text SEL to character TO of the text SEL2
  selection                what is selected: the focused input's or the selected text's node, from, to, text
  check [--target PX] [--contrast RATIO] [SEL]
                           usability problems (covered, small targets, cut-off text,
                           off-window, low contrast); fails when there are any, with
                           an "issues" list (rule, node, selector, message, rect) in the reply
  screenshot NAME [SEL] [--labels]
                           write NAME.png (window or SEL's box) and NAME.json;
                           --labels tags each button and input with its key
  expect [FLAGS] SEL [TEXT]
                           fail unless SEL matches (and its first match shows TEXT). FLAGS:
                           --not (fail when it holds instead), --count N (SEL matches exactly
                           N nodes; no TEXT), --state STATE (the first match is focused, checked,
                           disabled, open, hover, active, hidden, clipped, read-only, ...)
  wait [--timeout SECONDS] [FLAGS] SEL [TEXT]
                           reply once what expect would check holds (work the app does in the
                           background, say), with what changed meanwhile; fails after
                           SECONDS (5) of real time. FLAGS as for expect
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
  window close             ask the app to close the window, as its close button does (it may refuse; quit does not ask)
  window focus | blur      tell the app the window took the keyboard's focus, or lost it
  window hide | show | fullscreen [on|off] | maximized [on|off]
                           what the app or its user can do with the window
  windows                  the app's open windows: name, title, size, whether fullscreen, maximized or hidden
  @NAME COMMAND...         run COMMAND in the window NAME; without it a command goes to the main window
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
FROM_BRIDGE :: max(Origin) // the web page's `gler.run` (web.odin)

// The most bytes `css NAME PATH` reads from a file.
@(private)
MAX_CSS_FILE :: 16 * 1024 * 1024

@(private)
failed :: proc(format: string, args: ..any) -> Reply {
	return Reply{error = fmt.tprintf(format, ..args)}
}

// Runs one command line. `deferred` means the reply comes later from
// `finish_pending`, after the app has handled the events the command caused.
@(private, optimization_mode = "favor_size")
execute :: proc(ui: ^UI, line: string, origin: Origin) -> (reply: Reply, deferred: bool) {
	name, rest := split_window(line)
	win := ui.main
	if name != "" {
		found: bool
		if win, found = find_window(ui, name); !found do return failed("no window named '%s' (`windows` lists them)", name), false
	}
	return execute_in(win, rest, origin)
}

// The window a command line is for (`@settings click #save`), "" for the main
// one, and the command.
@(private)
split_window :: proc(line: string) -> (name, rest: string) {
	rest = strings.trim_space(line)
	if !strings.has_prefix(rest, "@") do return
	end := first_word_end(rest)
	return rest[1:end], strings.trim_space(rest[end:])
}

@(private)
execute_in :: proc(ui: ^UI, line: string, origin: Origin) -> (reply: Reply, deferred: bool) {
	update(ui)
	perf_present(ui) // what the commands before did, on screen before this one runs
	// Input commands that ran go into a recording as sent; the input they
	// cause is not recorded again.
	ui.main.in_command = true
	defer ui.main.in_command = false
	defer if ui.main.recording != nil && (deferred || reply.error == "") {
		if words, _ := split_words(strings.trim_space(line)); len(words) > 0 && (recorded_command(words[0]) || (words[0] == "clipboard" && len(words) > 1) || app_command_for(ui, words[0]) != nil) {
			record_line(ui, strings.trim_space(line))
			if words[0] == "size" do ui.recorded_size = ui.size // not again when the window reports it
		}
	}
	trimmed := strings.trim_space(line)
	words, werr := split_words(trimmed)
	if werr != "" do return failed("%s", werr), false
	if len(words) == 0 do return failed("empty command"), false
	cmd, args := words[0], words[1:]
	rest := strings.trim_space(trimmed[first_word_end(trimmed):]) // raw remainder, for selector commands
	if c := app_command_for(ui, cmd); c != nil {
		p := begin_pending(ui, origin, "done")
		p.app = true
		append(&ui.events, Event{kind = .Action, node = c.owner, action = c.action, source = .Command, text = clone(rest, ui.allocator)})
		return {}, true
	}
	b := strings.builder_make(context.temp_allocator)

	switch cmd {
	case "help":
		hb := strings.builder_make(context.temp_allocator)
		write_help(&hb, ui)
		strings.write_string(&b, `,"help":`)
		write_json_string(&b, strings.to_string(hb))

	case "tree":
		controls, depth := false, -1
		sel := rest
		for strings.has_prefix(sel, "--") {
			end := first_word_end(sel)
			flag := sel[:end]
			sel = strings.trim_space(sel[end:])
			ok := true
			switch flag {
			case "--controls": controls = true
			case "--depth":
				end = first_word_end(sel)
				depth, ok = strconv.parse_int(sel[:end])
				ok &&= depth >= 0
				sel = strings.trim_space(sel[end:])
			case:
				ok = false
			}
			if !ok do return failed("usage: tree [--controls] [--depth N] [SEL]"), false
		}
		nodes, err := matches_or_all(ui, sel)
		if err != "" do return failed("%s", err), false
		fmt.sbprintf(&b, `,"frame":%d,"tree":`, ui.frame)
		if controls {
			write_json_string(&b, controls_text(ui, nodes))
		} else {
			text := tree_text(ui, nodes, depth, ui.allocator)
			defer delete(text, ui.allocator)
			strings.builder_grow(&b, strings.builder_len(b) + len(text) + len(text) / 8) // its quotes and line ends are escaped
			write_json_string(&b, text)
		}

	case "diff":
		if len(args) != 0 do return failed("usage: diff"), false
		fmt.sbprintf(&b, `,"frame":%d,"diff":%s`, ui.frame, ui.last_diff if ui.last_diff != "" else "[]")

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
		sel, as_json := rest, false
		if len(args) > 0 && args[0] == "--json" {
			as_json = true
			sel = strings.trim_space(rest[len("--json"):])
		}
		node, err := first_match(ui, sel)
		if err != "" do return failed("%s", err), false
		if as_json {
			fmt.sbprintf(&b, `,"frame":%d,"explain":%s`, ui.frame, explain_json(ui, node, context.temp_allocator))
		} else {
			fmt.sbprintf(&b, `,"frame":%d,"text":`, ui.frame)
			write_json_string(&b, explain(ui, node, context.temp_allocator))
		}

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
		usage :: "usage: drop SEL FILE... | drop X Y FILE... | drop SEL --text TEXT | drop X Y --text TEXT"
		if len(args) < 2 do return failed(usage), false
		at: [2]f32
		names := args[1:]
		res := Click_Result.Clicked
		if pos, is_point := parse_point(args); is_point && len(args) >= 3 {
			at, names = pos, args[2:]
		} else {
			node, err := first_match(ui, args[0])
			if err != "" do return failed("%s", err), false
			at, res = click_point(ui, node)
		}
		text := names[0] == "--text"
		if text && len(names) != 2 do return failed(usage), false
		p := begin_pending(ui, origin, "")
		p.result = CLICK_RESULT_NAMES[res] if res != .Clicked else "dropped"
		if res != .Clicked do return {}, true
		if text {
			pointer_drop(ui, at, nil, names[1])
			return {}, true
		}
		files := make([]User_File, len(names), context.temp_allocator)
		for path, k in names {
			// As a file manager gives it: the whole path (a browser has the
			// name alone, and no contents to give here).
			name := absolute(path) if HAS_FILES else path
			_, size, regular := sys_stat(name)
			files[k] = {name = name, size = int(size) if regular else (-1 if HAS_FILES else 0)}
		}
		pointer_drop(ui, at, files)
		return {}, true

	case "files":
		if len(args) == 0 {
			write_file_request(&b, ui)
			break
		}
		if !ui.file_request.active do return failed("no file dialog is open"), false
		cancel := len(args) == 1 && args[0] == "--cancel"
		files, err := file_dialog_answer(ui, nil if cancel else args)
		if err != "" do return failed("%s", err), false
		begin_pending(ui, origin, "cancelled" if cancel else "picked")
		file_dialog_end(ui, files)
		return {}, true

	case "clipboard":
		switch {
		case len(args) == 0:
		case len(args) == 2 && args[0] == "set":
			set_clipboard(ui, args[1])
		case len(args) == 3 && args[0] == "html":
			if is_window_open(ui) do return failed("clipboard html works without a window: copy it in the program that has it"), false
			clipboard_take_html(ui, args[2], args[1])
		case len(args) == 2 && args[0] == "image":
			if err := set_clipboard_image(ui, args[1]); err != "" do return failed("%s: %s", args[1], err), false
		case:
			return failed(`usage: clipboard | clipboard set TEXT | clipboard html HTML TEXT | clipboard image PATH (quote text with spaces)`), false
		}
		strings.write_string(&b, `,"clipboard":`)
		write_json_string(&b, clipboard(ui))
		if html := clipboard_html(ui); html != "" {
			strings.write_string(&b, `,"html":`)
			write_json_string(&b, html)
		}
		if png, err := clipboard_image(ui, context.temp_allocator); err == "" {
			size := png_size(png)
			fmt.sbprintf(&b, `,"image":[%d,%d]`, size.x, size.y)
		}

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
			bring_into_view(ui, i)
			if !is_valid(ui, node) do return {}, true // its update removed it: still "hidden"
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
		if focused_input(ui) == 0 do return failed("no input, textarea or editable para has focus (use 'focus SEL', 'click SEL' or 'fill SEL TEXT')"), false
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
		if !is_editor(ui, node.index) do return failed("%s is a %s, not an input, a textarea or an editable para", node_key(ui, node.index), KIND_NAMES[ui.nodes[node.index].kind]), false
		if !focusable(ui, node.index) do return failed("%s cannot take focus (disabled or hidden)", node_key(ui, node.index)), false
		if !is_editable(ui, node.index) do return failed("%s is read-only", node_key(ui, node.index)), false
		begin_pending(ui, origin, "filled")
		focus(ui, node)
		i := node.index
		if in_document_selection(ui, i) do clear_text_selection(ui)
		value := edit_value(ui, i)
		ui.nodes[i].anchor = 0
		ui.nodes[i].caret = i32(len(value))
		if text := field_value(ui, i, args[1]); text != "" {
			replace_selection(ui, i, text, .Other)
		} else if value != "" {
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
		if kind == .Dropdown && option_off(node_ext(ui, i), k) do return failed("%s: option %q is disabled", node_key(ui, i), args[1]), false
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

	case "zoom":
		usage :: "usage: zoom SEL FACTOR | zoom X Y FACTOR [DX DY] (2: twice as large, 0.5: half; DX DY: how far the fingers moved to X Y)"
		if len(args) != 2 && len(args) != 3 && len(args) != 5 do return failed(usage), false
		factor, ok := parse_finite_f32(args[1 if len(args) == 2 else 2])
		if !ok || factor <= 0 do return failed(usage), false
		at, moved: [2]f32
		if len(args) > 2 {
			for k in 0 ..< 2 {
				at[k], ok = parse_finite_f32(args[k])
				if !ok do return failed(usage), false
				if len(args) < 5 do continue
				moved[k], ok = parse_finite_f32(args[3 + k])
				if !ok do return failed(usage), false
			}
		} else {
			node, err := first_match(ui, args[0])
			if err != "" do return failed("%s", err), false
			at, ok = aim_point(ui, node.index)
			if !ok do return failed("%s does not show", node_key(ui, node.index)), false
		}
		p := begin_pending(ui, origin, "")
		p.result = "zoomed" if pointer_zoom(ui, at, factor, moved) else "nothing to zoom"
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
		p.result = "scrolled" if scroll_into_view(ui, node) else "already in view"
		return {}, true

	case "select":
		usage :: "usage: select SEL [FROM TO] | select SEL FROM SEL2 TO (characters, FROM and TO from 0)"
		if len(args) != 1 && len(args) != 3 && len(args) != 4 do return failed(usage), false
		node, err := first_match(ui, args[0])
		if err != "" do return failed("%s", err), false
		i := node.index
		kind := ui.nodes[i].kind
		field := is_editor(ui, i) // an editable paragraph too: focused
		if !field && !selectable(ui, i) do return failed("%s is a %s with no selectable text (inputs, textareas and text without user-select: none)", node_key(ui, i), KIND_NAMES[kind]), false
		if field && field_opts(ui, i).password do return failed("%s is a password field", node_key(ui, i)), false
		if hidden(ui, i) || (field && !focusable(ui, i)) do return failed("%s cannot be selected in (disabled or hidden)", node_key(ui, i)), false
		if len(args) == 4 { // on into another text
			node2, err2 := first_match(ui, args[2])
			if err2 != "" do return failed("%s", err2), false
			ends := [2]u32{i, node2.index}
			document := same_document(ui, i, node2.index)
			offsets: [2]int
			for e, k in ends {
				if document && !document_reached(ui, e) do return failed("%s cannot be selected in (disabled or hidden)", node_key(ui, e)), false
				if !document && (ui.nodes[e].kind != .Text || !selection_takes(ui, e) || hidden(ui, e) || !text_reached(ui, i, e)) do return failed("%s is no text a selection from %s can reach (texts and paragraphs of the same dialog or window, not editable, not in a control; or parts of one document)", node_key(ui, e), node_key(ui, i)), false
				whole := content_text(ui, e)
				count := strings.rune_count(whole)
				at, ok := strconv.parse_int(args[1 + 2 * k])
				if !ok || at < 0 || at > count do return failed("%s has %d characters: FROM and TO go from 0 to %d", node_key(ui, e), count, count), false
				offsets[k] = byte_of_rune(whole, at)
			}
			begin_pending(ui, origin, "selected")
			if document {
				document_select(ui, ends[0], offsets[0], ends[1], offsets[1])
			} else {
				blur(ui)
				select_texts(ui, ends[0], offsets[0], ends[1], offsets[1])
			}
			set_primary_selection(ui)
			return {}, true
		}
		text := edit_value(ui, i)
		n := strings.rune_count(text)
		from, to := 0, n
		if len(args) == 3 {
			ok1, ok2: bool
			from, ok1 = strconv.parse_int(args[1])
			to, ok2 = strconv.parse_int(args[2])
			if !ok1 || !ok2 || from < 0 || to < 0 || from > n || to > n do return failed("%s has %d characters: FROM and TO go from 0 to %d", node_key(ui, i), n, n), false
		}
		begin_pending(ui, origin, "selected")
		if field {
			focus(ui, node)
			set_selection(ui, node, byte_of_rune(text, from), byte_of_rune(text, to))
		} else {
			blur(ui)
			select_texts(ui, i, byte_of_rune(text, from), i, byte_of_rune(text, to))
		}
		set_primary_selection(ui)
		return {}, true

	case "selection":
		if len(args) != 0 do return failed("usage: selection"), false
		sel := read_selection(ui)
		fmt.sbprintf(&b, `,"frame":%d,"selection":`, ui.frame)
		if sel.node == 0 {
			strings.write_string(&b, "null")
		} else {
			strings.write_string(&b, `{"node":`)
			write_json_string(&b, node_key(ui, sel.node))
			fmt.sbprintf(&b, `,"from":%d`, sel.from)
			if sel.last != 0 {
				strings.write_string(&b, `,"to_node":`)
				write_json_string(&b, node_key(ui, sel.last))
			}
			fmt.sbprintf(&b, `,"to":%d,"text":`, sel.to)
			write_json_string(&b, sel.text)
			strings.write_byte(&b, '}')
		}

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
			xb := strings.builder_make(context.temp_allocator)
			fmt.sbprintf(&xb, `,"frame":%d,"issues":`, ui.frame)
			write_issues(&xb, ui, issues[:])
			return Reply{error = strings.to_string(eb), extra = strings.to_string(xb)}, false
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
			ui.main.run.screenshots += 1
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
		ui.main.run.screenshots += 1

	case "expect":
		e, err := parse_expectation(args, false)
		if err != "" do return failed("%s", err), false
		if unmet, _ := check_expectation(ui, e, &b, true); unmet != "" do return failed("%s", unmet), false

	case "wait":
		e, err := parse_expectation(args, true)
		if err != "" do return failed("%s", err), false
		unmet, bad := check_expectation(ui, e, &b, origin == FROM_BRIDGE)
		if unmet != "" {
			if bad do return failed("%s", unmet), false
			// `gler.run` answers before it returns, and the page (its fetches,
			// timers) runs only after that.
			if origin == FROM_BRIDGE do return failed("%s (`wait` cannot hold up the page: ask again later with `expect`)", unmet), false
			begin_waiting(ui, origin, e)
			return {}, true
		}
		strings.write_string(&b, `,"result":"met","diff":[]`)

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
			if ui.main.recording == nil do return failed("not recording"), false
			path, n, write_err := stop_recording(ui)
			if write_err != "" do return failed("recording to %s is incomplete (%d commands written): %s", path, n, write_err), false
			strings.write_string(&b, `,"recording":`)
			write_json_string(&b, path)
			fmt.sbprintf(&b, `,"active":false,"commands":%d`, n)
		case len(args) == 1:
			if err := start_recording(ui, args[0]); err != "" do return failed("%s", err), false
			strings.write_string(&b, `,"recording":`)
			write_json_string(&b, ui.main.recording.path)
			fmt.sbprintf(&b, `,"active":true,"commands":%d`, ui.main.recording.commands)
		case len(args) == 0:
			if ui.main.recording == nil do return failed("not recording"), false
			if ui.main.recording.err != "" do return failed("recording to %s has failed (%d commands written): %s; `record stop` ends it", ui.main.recording.path, ui.main.recording.commands, ui.main.recording.err), false
			strings.write_string(&b, `,"recording":`)
			write_json_string(&b, ui.main.recording.path)
			fmt.sbprintf(&b, `,"active":true,"commands":%d`, ui.main.recording.commands)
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
		fmt.sbprintf(&b, `,"clock":%d,"paused":%v,"transitions":%d,"animations":%d`, clock_ms(ui), ui.main.clock.paused, len(ui.transitions), moving)

	case "size":
		w, h: f32
		ok := len(args) == 2
		if ok do w, ok = parse_finite_f32(args[0])
		if ok do h, ok = parse_finite_f32(args[1])
		if !ok || w <= 0 || h <= 0 do return failed("usage: size W H (positive numbers)"), false
		if w > MAX_WINDOW_SIDE || h > MAX_WINDOW_SIDE do return failed("at most %d px a side", MAX_WINDOW_SIDE), false
		set_window_size(ui, {w, h}) // the window manager may pick another size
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
			if is_window_open(ui) do return failed("perf frames: the app has a window, whose frames are timed already"), false
			perf_frames_on(ui, f32(scale))
			fmt.sbprintf(&b, `,"frame":%d`, ui.frame)
		case len(args) == 2 && args[0] == "frames" && args[1] == "off":
			perf_frames_off(ui)
			fmt.sbprintf(&b, `,"frame":%d`, ui.frame)
		case:
			return failed("usage: perf | perf reset | perf frames on [SCALE] | perf frames off"), false
		}

	case "windows":
		if len(args) != 0 do return failed("usage: windows"), false
		strings.write_string(&b, `,"windows":[`)
		for w, k in ui.main.windows {
			if k > 0 do strings.write_byte(&b, ',')
			strings.write_string(&b, `{"name":`)
			write_json_string(&b, w.config.name)
			strings.write_string(&b, `,"title":`)
			write_json_string(&b, window_title(w))
			fmt.sbprintf(&b, `,"size":[%v,%v],"fullscreen":%v,"maximized":%v,"hidden":%v`, w.size.x, w.size.y, w.window.fullscreen, w.window.maximized, w.window.hidden)
			when MOBILE do fmt.sbprintf(&b, `,"scale":%v,"place":[%d,%d],"gpu":%v`, w.window.scale, w.window.place.x, w.window.place.y, w.window.backend == .Gpu)
			strings.write_byte(&b, '}')
		}
		strings.write_byte(&b, ']')

	case "window":
		what := args[0] if len(args) == 1 || (len(args) == 2 && (args[1] == "on" || args[1] == "off")) else ""
		if len(args) == 2 && what != "fullscreen" && what != "maximized" do what = ""
		on := len(args) != 2 || args[1] == "on"
		p: ^Pending
		switch what {
		case "fullscreen":
			begin_pending(ui, origin, "done")
			set_window_fullscreen(ui, on)
		case "maximized":
			begin_pending(ui, origin, "done")
			set_window_maximized(ui, on)
		case "hide", "show":
			begin_pending(ui, origin, "done")
			set_window_hidden(ui, what == "hide")
		case "close":
			p = begin_pending(ui, origin, "closing")
			p.close = true
			close_request(ui)
		case "focus", "blur":
			begin_pending(ui, origin, "done")
			window_focus_moved(ui, what == "focus")
		case:
			return failed("usage: window close | focus | blur | hide | show | fullscreen [on|off] | maximized [on|off]"), false
		}
		return {}, true

	case "quit":
		ui.main.quit = true

	case:
		return failed("%s", unknown_command(ui, cmd)), false
	}
	return Reply{ok = true, body = strings.to_string(b)}, false
}

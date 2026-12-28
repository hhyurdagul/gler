package gler

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strings"

// Recording: what a person does in the window, and the input commands an
// agent sends, written as a commands file that `APP run FILE` replays.
// Buttons and inputs are recorded by key (`click #save`), so a replay
// survives layout changes; other clicks and drags by position. Where the
// recording can tell what a person meant it writes that instead of the raw
// input: text typed into an empty input clicked on is `fill #name "Ana"`, an
// option chosen from a dropdown, radio group or tabs is `choose #size Large`,
// a slider moved by the pointer is `slide #vol 40`, a text range selected by
// dragging in an input or text is `select #note 3 9`, a paste puts its text
// on the clipboard first (`clipboard set "..."`, unless a copy or an earlier
// set made it the same) and files dropped on the window are `drop`. Typed
// text otherwise becomes `type`, other keys `key`; consecutive ones merge
// into one line, as do wheel steps at one point and window resizes.

@(private)
Recording :: struct {
	ui:       ^UI,    // the window the merging line and the press below are of (record_switch)
	path:     string, // absolute, owned
	file:     Sys_File,
	allocator: runtime.Allocator,
	commands: int, // complete lines written to the file
	err:      string, // the first write or close error, owned; "" while all is well
	merging:  Record_Merge,
	typed:    strings.Builder,
	keys:     strings.Builder,
	altgr:    int, // len(keys) + 1 before the key that may be AltGr's was added (take_back_altgr), 0 = none
	wheel_at: [2]f32,
	wheel:    [2]f32,
	zoom_at:  [2]f32,
	zoom_moved: [2]f32,
	zoom:     f32,
	pressing: bool,
	press_at: [2]f32,
	press_key: string, // key of the button or input pressed, "" for anything else
	press_clicks: int,
	press_empty: bool, // the press is on an empty input that can be typed in
	press_mods: Mods,
	dragged:  bool,
	click:    string, // the click being merged (Click): its target (a quoted key, or "X Y"), owned
	clicks:   int,    // ...presses in a row so far
	click_mods: Mods,
	click_fill: bool, // the click (Click) was on an empty input: typing next makes `fill`
	fill:     string, // the input's quoted key while typed text is the value of a `fill` (Typed), owned
	// What the press now down may be written as instead of raw input (owned
	// strings, "" for none): a `choose`, the slider's key, the input or text
	// whose selection a drag makes.
	press_choose: string,
	press_choose_target: string, // a dropdown's quoted key: its opening click (Click) is dropped for `choose`
	press_slider: string,
	press_select: Node,
	clip_known: string, // what the clipboard holds as a replay would have it (owned)
}

@(private)
Record_Merge :: enum u8 {
	None,
	Typed,
	Keys,
	Wheel,
	Zoom,
	Click, // clicks in a row at one place, one `click --clicks N` line
}

@(private)
DRAG_THRESHOLD :: 3 // px the pointer moves while held before a click becomes a drag

// Starts recording input to `path` (created or truncated): what reaches the
// UI through the window or the input procs, and input commands as sent.
// Returns an error message, "" on success.
@(require_results)
start_recording :: proc(ui: ^UI, path: string) -> string {
	when !GLER_TOOLING {
		return "recording is not compiled in (-define:GLER_TOOLING=false)"
	} else {
		if ui.main.recording != nil do return fmt.tprintf("already recording to %s", ui.main.recording.path)
		f, err := sys_create(path)
		if err != "" do return err
		if herr := sys_append(f, "# Recorded by gler; replay with: APP run FILE\n"); herr != "" {
			sys_close(f)
			return fmt.tprintf("cannot write %s: %s", path, herr)
		}
		r := new(Recording, ui.allocator)
		r.allocator = ui.allocator
		r.ui = ui.main
		r.path = strings.clone(absolute(path), ui.allocator)
		r.file = f
		r.typed = strings.builder_make(ui.allocator)
		r.keys = strings.builder_make(ui.allocator)
		ui.main.recording = r
		for w in ui.main.windows do w.recorded_size = {}
		record_size(ui.main)
		return ""
	}
}

// Stops recording; returns the file's path (temp allocated), the number of
// commands written and the first error writing or closing the file, "" when
// the file is complete (temp allocated). Does nothing when not recording.
stop_recording :: proc(ui: ^UI) -> (path: string, commands: int, err: string) {
	r := ui.main.recording
	if r == nil do return "", 0, ""
	record_flush(ui)
	if cerr := sys_close(r.file); cerr != "" do record_failed(r, cerr)
	path = strings.clone(r.path, context.temp_allocator)
	commands = r.commands
	err = strings.clone(r.err, context.temp_allocator)
	delete(r.err, ui.allocator)
	delete(r.path, ui.allocator)
	delete(r.press_key, ui.allocator)
	delete(r.click, ui.allocator)
	delete(r.fill, ui.allocator)
	delete(r.press_choose, ui.allocator)
	delete(r.press_choose_target, ui.allocator)
	delete(r.press_slider, ui.allocator)
	delete(r.clip_known, ui.allocator)
	strings.builder_destroy(&r.typed)
	strings.builder_destroy(&r.keys)
	free(r, ui.allocator)
	ui.main.recording = nil
	return
}

@(private)
record_line :: proc(ui: ^UI, line: string) {
	record_switch(ui)
	record_flush(ui)
	write_record_line(ui.main.recording, line)
}

// What is recorded next is `ui`'s: a line of another window still being
// merged is written first, and what the pointer began there is over.
@(private)
record_switch :: proc(ui: ^UI) {
	r := ui.main.recording
	if r.ui == ui do return
	record_flush(ui)
	r.ui = ui
	r.pressing = false
	if ui.recorded_size == {} do record_size(ui) // open since before the recording: a replay may not have it unless it is used
}

// Writes one line in one write, behind its window's name when that is not
// the main one (`@settings click #save`). Only a line that was written whole counts;
// after the first failure nothing more is written (the file is incomplete
// anyway) and `r.err` keeps the reason.
@(private)
write_record_line :: proc(r: ^Recording, line: string) {
	if r.err != "" do return
	at := "" if r.ui == r.ui.main else fmt.tprintf("@%s ", r.ui.config.name)
	if err := sys_append(r.file, strings.concatenate({at, line, "\n"}, context.temp_allocator)); err != "" {
		record_failed(r, err)
		return
	}
	r.commands += 1
}

@(private)
record_failed :: proc(r: ^Recording, err: string) {
	if r.err == "" do r.err = strings.clone(err, r.allocator)
}

// Writes the merged line in progress, if any.
@(private)
record_flush :: proc(ui: ^UI) {
	r := ui.main.recording
	switch r.merging {
	case .None:
	case .Typed:
		if r.fill != "" {
			write_record_line(r, fmt.tprintf("fill %s %s", r.fill, quote_arg(strings.to_string(r.typed))))
			delete(r.fill, r.allocator)
			r.fill = ""
		} else {
			write_record_line(r, fmt.tprintf("type %s", quote_arg(strings.to_string(r.typed))))
		}
		strings.builder_reset(&r.typed)
	case .Keys:
		write_record_line(r, fmt.tprintf("key%s", strings.to_string(r.keys)))
		strings.builder_reset(&r.keys)
		r.altgr = 0
	case .Wheel:
		write_record_line(r, fmt.tprintf("wheel %v %v %v %v", math.round(r.wheel_at.x), math.round(r.wheel_at.y), math.round(r.wheel.x), math.round(r.wheel.y)))
		r.wheel = {}
	case .Zoom:
		moved := fmt.tprintf(" %.1f %.1f", r.zoom_moved.x, r.zoom_moved.y) if r.zoom_moved != {} else ""
		write_record_line(r, fmt.tprintf("zoom %v %v %.6g%s", math.round(r.zoom_at.x), math.round(r.zoom_at.y), r.zoom, moved))
	case .Click:
		write_record_line(r, fmt.tprintf("click%s%s %s", fmt.tprintf(" --clicks %d", r.clicks) if r.clicks > 1 else "", mods_flag(r.click_mods), r.click))
		delete(r.click, r.allocator)
		r.click = ""
	}
	r.merging = .None
}

// ` --mods ctrl+shift` for a click with modifiers, "" without.
@(private)
mods_flag :: proc(mods: Mods) -> string {
	if mods == {} do return ""
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, " --mods ")
	for m in Mod do if m in mods {
		if strings.builder_len(b) > len(" --mods ") do strings.write_byte(&b, '+')
		strings.write_string(&b, MOD_NAMES[m])
	}
	return strings.to_string(b)
}

@(private)
record_merge :: proc(ui: ^UI, kind: Record_Merge) {
	if ui.main.recording.merging != kind do record_flush(ui)
	ui.main.recording.merging = kind
}

// Input commands are recorded as sent, once they ran (or were accepted).
@(private)
recorded_command :: proc(cmd: string) -> bool {
	switch cmd {
	case "click", "drag", "drop", "hover", "move", "down", "up", "focus", "blur", "type", "key", "fill", "choose", "slide", "select", "wheel", "zoom", "scroll", "size", "popover", "files", "window":
		return true
	}
	return false
}

// What the user picked in a system file dialog.
@(private)
record_files :: proc(ui: ^UI, files: []User_File) {
	when GLER_TOOLING {
		if live_recording(ui) == nil do return
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "files")
		for f in files {
			strings.write_byte(&b, ' ')
			strings.write_string(&b, quote_arg(f.name))
		}
		if len(files) == 0 do strings.write_string(&b, " --cancel")
		record_line(ui, strings.to_string(b))
	}
}

// The recording that direct input goes to: none while a command runs (the
// command itself is recorded).
@(private)
live_recording :: proc(ui: ^UI) -> ^Recording {
	if ui.main.in_command || ui.main.recording == nil do return nil
	record_switch(ui)
	return ui.main.recording
}

// How far below the window's top the app's content starts: the height of
// Gler's title bar, which `APP run` does not have. A recording is made in
// the app's space, as a run replays it: points move up by this, the size
// leaves it out, and presses on the bar are not recorded.
@(private)
record_top :: proc(ui: ^UI) -> f32 {
	t := live(ui, ui.titlebar)
	if t == 0 || hidden(ui, t) do return 0
	r := ui.nodes[t].rect
	return max(0, r.y + r.h + ui.nodes[t].edges[MARGIN][2])
}

@(private)
record_size :: proc(ui: ^UI) {
	when GLER_TOOLING {
		if ui.main.recording == nil || ui.recorded_size == ui.size do return
		ui.recorded_size = ui.size
		record_line(ui, fmt.tprintf("size %v %v", math.round(ui.size.x), math.round(ui.size.y - record_top(ui))))
	}
}

// The user asks to close the window (its close button is not recorded, nor the
// system's). The main one too: the app may refuse, with a question that what
// is recorded next answers. Not a window the recording has nothing of: a
// replay may not have it (record_switch).
@(private)
record_close :: proc(ui: ^UI) {
	when GLER_TOOLING do if ui.main.recording != nil && !ui.main.in_command && ui.recorded_size != {} do record_line(ui, "window close")
}

@(private)
record_press :: proc(ui: ^UI, pos: [2]f32, clicks: int, mods: Mods) {
	when GLER_TOOLING {
		r := live_recording(ui)
		if r == nil do return
		update(ui)
		if in_chrome(ui, hit_test(ui, pos)) do return // window chrome: nothing to replay
		r.pressing, r.press_at, r.dragged = true, pos, false
		r.press_clicks, r.press_mods = clicks, mods
		delete(r.press_key, ui.allocator)
		delete(r.press_choose, ui.allocator)
		delete(r.press_choose_target, ui.allocator)
		delete(r.press_slider, ui.allocator)
		r.press_key, r.press_choose, r.press_choose_target, r.press_slider, r.press_select = "", "", "", "", {}
		_, _, _, on_bar := scrollbar_at(ui, pos)
		// A press on a node that tracks the pointer is where it was: by the
		// point (`click X Y`, or `down` and `up` for a drag).
		if hit := hit_test(ui, pos); hit != 0 && !on_bar && tracker_of(ui, hit) == 0 {
			record_meaning(ui, r, hit)
			// A control, or the clickable box the press is in, is recorded by
			// its key (`click KEY` replays at its center) when that does the
			// same: the press was at the center, or where it was does not
			// matter (not a slider's value or a field's caret) and the
			// center has the same thing to act on (not a button inside a
			// clickable box). Else by the point.
			target := hit if is_control(ui.nodes[hit].kind) else clickable_box_of(ui, hit)
			if target != 0 {
				center, shown := aim_point(ui, target)
				at_center := shown && abs(center.x - pos.x) <= 0.5 && abs(center.y - pos.y) <= 0.5
				k := ui.nodes[target].kind
				// Where in an empty input does not matter either: the caret is at 0.
				anywhere := k != .Slider && (!is_field(k) || ui.nodes[target].text == "") && shown && actionable(ui, hit_test(ui, center)) == actionable(ui, hit) && is_ancestor_or_self(ui, target, hit_test(ui, center))
				if at_center || anywhere do r.press_key = strings.clone(node_key(ui, target), ui.allocator)
				r.press_empty = is_field(k) && !field_opts(ui, target).password && ui.nodes[target].text == "" && is_editable(ui, target)
			}
		}
	}
}

// What the press on `hit` may be recorded as instead of raw input (see the
// top of the file), noted in `r` for its release.
@(private)
record_meaning :: proc(ui: ^UI, r: ^Recording, hit: u32) {
	kind := ui.nodes[hit].kind
	owned :: proc(ui: ^UI, s: string) -> string {return strings.clone(s, ui.allocator)}
	switch {
	case kind == .Slider && focusable(ui, hit):
		r.press_slider = owned(ui, node_key(ui, hit))
	case kind == .Option:
		// An option of an open dropdown's popup: choose it by its text.
		popup := ui.nodes[hit].parent
		dd := ui.nodes[popup].parent if popup != 0 else 0
		if dd == 0 || ui.nodes[dd].kind != .Dropdown || dd != live(ui, ui.open_dropdown) || .Popup not_in ui.nodes[popup].flags do return
		k := 0
		for c := ui.nodes[popup].first_child; c != hit; c = ui.nodes[c].next_sibling do if !is_generated(ui, c) do k += 1
		if !recordable_option(ui, dd, k) do return
		r.press_choose = owned(ui, fmt.tprintf("choose %s %s", quote_arg(node_key(ui, dd)), quote_arg(node_ext(ui, dd).options[k])))
		r.press_choose_target = owned(ui, quote_arg(node_key(ui, dd)))
	case kind == .Radio || kind == .Tab:
		g := choice_group(ui, hit)
		if g == 0 || !focusable(ui, hit) do return
		k := item_index(ui, hit)
		if !recordable_option(ui, g, k) do return
		r.press_choose = owned(ui, fmt.tprintf("choose %s %s", quote_arg(node_key(ui, g)), quote_arg(node_ext(ui, g).options[k])))
	case:
		// A drag in an input or selectable text selects a range.
		owner := hit if is_field(kind) else text_owner(ui, hit)
		if owner == 0 || !(is_field(ui.nodes[owner].kind) && focusable(ui, owner) && !field_opts(ui, owner).password || selectable(ui, owner)) do return
		r.press_select = handle(ui, owner)
	}
}

// Option `k` of dropdown or group `g` is what `choose` finds by its text
// (the first option with that text).
@(private)
recordable_option :: proc(ui: ^UI, g: u32, k: int) -> bool {
	options := node_ext(ui, g).options
	if k < 0 || k >= len(options) do return false
	found, _ := option_index(ui, g, options[k])
	return found == k
}

@(private)
record_motion :: proc(ui: ^UI, pos: [2]f32) {
	when GLER_TOOLING {
		r := live_recording(ui)
		if r == nil || !r.pressing do return
		d := pos - r.press_at
		if d.x * d.x + d.y * d.y > DRAG_THRESHOLD * DRAG_THRESHOLD do r.dragged = true
	}
}

@(private)
record_release :: proc(ui: ^UI, pos: [2]f32) {
	when GLER_TOOLING {
		r := live_recording(ui)
		if r == nil || !r.pressing do return
		record_motion(ui, pos) // a release away from the press is a drag, even without motion events
		r.pressing = false
		top := record_top(ui)
		p := [2]f32{math.round(r.press_at.x), math.round(r.press_at.y - top)}
		if record_meant(ui, r, pos) do return
		if r.dragged {
			record_line(ui, fmt.tprintf("down %v %v", p.x, p.y))
			record_line(ui, fmt.tprintf("up %v %v", math.round(pos.x), math.round(pos.y - top)))
			return
		}
		target := quote_arg(r.press_key) if r.press_key != "" else fmt.tprintf("%v %v", p.x, p.y)
		// The next click of a run (a double or triple click) at the same
		// place adds to the one before.
		if r.merging == .Click && r.click == target && r.press_clicks == r.clicks + 1 && r.press_mods == r.click_mods {
			r.clicks += 1
			return
		}
		record_flush(ui)
		r.merging = .Click
		r.click = strings.clone(target, r.allocator)
		r.clicks, r.click_mods = 1, r.press_mods
		r.click_fill = r.press_empty && r.press_key != "" && r.press_clicks == 1 && r.press_mods == {}
	}
}

// Writes the release of the press now ending as what it meant (record_meaning)
// when that does what the raw input did: returns true when it did.
@(private)
record_meant :: proc(ui: ^UI, r: ^Recording, pos: [2]f32) -> bool {
	switch {
	case r.press_slider != "":
		node, found, _ := find_match(ui, r.press_slider)
		if !found do return false
		record_flush(ui)
		write_record_line(r, fmt.tprintf("slide %s %v", quote_arg(r.press_slider), node_ext(ui, node.index).value))
		return true
	case r.press_choose != "":
		// Released where it was pressed, once: a click that chooses.
		if r.press_clicks != 1 || r.press_mods != {} || r.dragged || hit_test(ui, pos) != hit_test(ui, r.press_at) do return false
		// The click that opened the dropdown is part of the choosing.
		if r.merging == .Click && r.clicks == 1 && r.click_mods == {} && r.press_choose_target != "" && r.click == r.press_choose_target {
			delete(r.click, r.allocator)
			r.click, r.merging = "", .None
		}
		record_flush(ui)
		write_record_line(r, r.press_choose)
		return true
	case r.dragged && live(ui, r.press_select) != 0:
		// A release away from the press moves the pointer first (pointer_up
		// does that next): the selection ends where it did.
		pointer_move(ui, pos)
		i := live(ui, r.press_select)
		if i == 0 do return false
		if live(ui, ui.spread.to) != 0 {
			sel := read_selection(ui)
			record_flush(ui)
			write_record_line(r, fmt.tprintf("select %s %d %s %d", quote_arg(node_key(ui, sel.node)), sel.from, quote_arg(node_key(ui, sel.last)), sel.to))
			return true
		}
		if ui.nodes[i].caret == ui.nodes[i].anchor do return false
		text := ui.nodes[i].text if is_field(ui.nodes[i].kind) else content_text(ui, i)
		a, c := min(int(ui.nodes[i].anchor), len(text)), min(int(ui.nodes[i].caret), len(text))
		record_flush(ui)
		write_record_line(r, fmt.tprintf("select %s %d %d", quote_arg(node_key(ui, i)), strings.rune_count(text[:a]), strings.rune_count(text[:c])))
		return true
	}
	return false
}

// A press of a button other than the left one, recorded as a click of it
// where it was (its release ends it there).
@(private)
record_aux :: proc(ui: ^UI, pos: [2]f32, button: Mouse_Button, mods: Mods) {
	when GLER_TOOLING {
		if live_recording(ui) == nil do return
		update(ui)
		if in_chrome(ui, hit_test(ui, pos)) do return
		record_line(ui, fmt.tprintf("click --button %s%s %v %v", MOUSE_BUTTON_NAMES[button], mods_flag(mods), math.round(pos.x), math.round(pos.y - record_top(ui))))
	}
}

// The press going on is not to be recorded.
@(private)
record_forget_press :: proc(ui: ^UI) {
	when GLER_TOOLING do if r := live_recording(ui); r != nil do r.pressing = false
}

// A press that ended without a release (pointer_cancel): a drag is recorded
// as one (it moved things), a press that did not move as nothing.
@(private)
record_cancel :: proc(ui: ^UI) {
	when GLER_TOOLING {
		r := live_recording(ui)
		if r == nil || !r.pressing do return
		r.pressing = false
		if !r.dragged do return
		top := record_top(ui)
		record_line(ui, fmt.tprintf("down %v %v", math.round(r.press_at.x), math.round(r.press_at.y - top)))
		record_line(ui, fmt.tprintf("up %v %v", math.round(ui.pointer.x), math.round(ui.pointer.y - top)))
	}
}

@(private)
record_wheel :: proc(ui: ^UI, pos, delta: [2]f32) {
	when GLER_TOOLING {
		r := live_recording(ui)
		if r == nil do return
		at := pos - {0, record_top(ui)}
		// Turns at one place in one direction add up (pointer_wheel); one
		// that turns back is a line of its own.
		if r.merging == .Wheel && (r.wheel_at != at || !wheel_turns_add(r.wheel, delta)) do record_flush(ui)
		record_merge(ui, .Wheel)
		r.wheel_at = at
		r.wheel += delta
	}
}

// Zooms at one place are one, the factors multiplied.
@(private)
record_zoom :: proc(ui: ^UI, pos: [2]f32, factor: f32, moved: [2]f32) {
	when GLER_TOOLING {
		r := live_recording(ui)
		if r == nil do return
		at := pos - {0, record_top(ui)}
		if r.merging == .Zoom && (r.zoom_at != at || moved != {}) do record_flush(ui)
		if r.merging != .Zoom do record_flush(ui)
		r.zoom = r.zoom * factor if r.merging == .Zoom else factor
		if r.merging != .Zoom do r.zoom_moved = moved
		r.merging, r.zoom_at = .Zoom, at
	}
}

// A real keyboard sends a printable key both as a key and as the text it
// types: while an input has focus, the text alone is recorded (`type`), so a
// replay does not type it twice. A key that may be AltGr's is recorded
// until the text it typed takes it back (record_take_back_key).
@(private)
record_key :: proc(ui: ^UI, key: Key, mods: Mods) {
	when GLER_TOOLING {
		r := live_recording(ui)
		if r == nil || key == .None do return // (the `key` command names keys: a character without one is left out)
		r.altgr = 0
		if is_printable_key(key) && mods & TYPING_BLOCKERS == {} && focused_input(ui) != 0 do return
		record_merge(ui, .Keys)
		if may_be_altgr(key, mods) && focused_input(ui) != 0 do r.altgr = strings.builder_len(r.keys) + 1
		strings.write_byte(&r.keys, ' ')
		strings.write_string(&r.keys, key_string(key, mods))
	}
}

// Drops the key record_key added last: AltGr pressed it, and the text it
// typed is recorded instead (take_back_altgr).
@(private)
record_take_back_key :: proc(ui: ^UI) {
	when GLER_TOOLING {
		r := live_recording(ui)
		if r == nil || r.altgr == 0 do return
		resize(&r.keys.buf, r.altgr - 1)
		r.altgr = 0
		if len(r.keys.buf) == 0 do r.merging = .None
	}
}

@(private)
record_text :: proc(ui: ^UI, text: string) {
	when GLER_TOOLING {
		r := live_recording(ui)
		if r == nil || text == "" do return
		// The first typing into an empty input just clicked on: the click and
		// the text are one `fill`.
		if r.merging == .Click && r.click_fill && r.clicks == 1 && r.click_mods == {} {
			r.fill, r.click, r.merging = r.click, "", .Typed
		}
		record_merge(ui, .Typed)
		strings.write_string(&r.typed, text)
	}
}

// One command argument, always quoted, as `split_words` reads it back (keys
// and typed text may hold spaces, quotes, backslashes, tabs or newlines). A
// command is one line: a carriage return (a CR LF line break) is dropped.
// Recordings and `ctl` (command_line) write arguments with it.
@(private)
quote_arg :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '"')
	for ch in transmute([]u8)s {
		switch ch {
		case '"', '\\': strings.write_byte(&b, '\\')
		case '\n':
			strings.write_string(&b, `\n`)
			continue
		case '\t':
			strings.write_string(&b, `\t`)
			continue
		case '\r':
			continue
		}
		strings.write_byte(&b, ch)
	}
	strings.write_byte(&b, '"')
	return strings.to_string(b)
}

// A paste (Ctrl+V into an input, the key already recorded): a replay has the
// clipboard its own copies and `clipboard set`s left, so the text pasted is
// put there first unless the replay has it already.
@(private)
record_paste :: proc(ui: ^UI, text: string, html := "") {
	when GLER_TOOLING {
		r := live_recording(ui)
		if r == nil || html == "" && (text == "" || text == r.clip_known) do return
		// The key line in progress ends with the paste's key: it comes after.
		last: string
		if r.merging == .Keys {
			keys := strings.to_string(r.keys)
			if at := strings.last_index_byte(keys, ' '); at >= 0 {
				last = strings.clone(keys[at:], context.temp_allocator)
				resize(&r.keys.buf, at)
				if at == 0 do r.merging = .None
			}
		}
		record_flush(ui)
		if html != "" {
			write_record_line(r, fmt.tprintf("clipboard html %s %s", quote_arg(html), quote_arg(text)))
			delete(r.clip_known, r.allocator)
			r.clip_known = "" // (the same text without it is another paste)
		} else do write_record_line(r, fmt.tprintf("clipboard set %s", quote_arg(text)))
		if last != "" {
			r.merging = .Keys
			strings.write_string(&r.keys, last)
		}
	}
}

// What a copy or `clipboard set` put on the clipboard: a replay does the
// same, so a paste of it needs no `clipboard set`.
@(private)
record_clipboard :: proc(ui: ^UI, text: string) {
	when GLER_TOOLING {
		r := ui.main.recording
		if r == nil do return
		next := strings.clone(text, r.allocator) // `text` may be r.clip_known
		delete(r.clip_known, r.allocator)
		r.clip_known = next
	}
}

// Files dropped on the window at `pos`: a `drop` on the node that gets them
// when the center of that node leads to it, else at the point.
@(private)
record_drop :: proc(ui: ^UI, pos: [2]f32, files: []User_File) {
	when GLER_TOOLING {
		if live_recording(ui) == nil || len(files) == 0 do return
		update(ui)
		hit := hit_test(ui, pos)
		target := event_target(ui, hit) if hit != 0 else ui.root
		if in_chrome(ui, target) do target = ui.root
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "drop ")
		center, shown := aim_point(ui, target)
		if ch := hit_test(ui, center); shown && ch != 0 && event_target(ui, ch) == target && !in_chrome(ui, ch) {
			strings.write_string(&b, quote_arg(node_key(ui, target)))
		} else {
			fmt.sbprintf(&b, "%v %v", math.round(pos.x), math.round(pos.y - record_top(ui)))
		}
		for f in files {
			strings.write_byte(&b, ' ')
			strings.write_string(&b, quote_arg(f.name))
		}
		record_line(ui, strings.to_string(b))
	}
}
